---
status: draft # draft | ready | in-progress | shipped
date: 2026-12-04
depends_on: [spec-003, spec-008, spec-012, spec-015, adr-001, adr-004, adr-006, adr-015]
---

# Spec 025: Searchable resources and a declaration-only global search

A host app marks Ash resources searchable with a `searchable do ... end` block (the `Flicker.Searchable` Spark extension) and declares one provider module with `use Flicker.Searchable.Provider`. `Flicker.palette/1` over that provider searches every searchable resource in one call, reads each as the actor, ranks a typed exact reference first, and narrows by scope facets such as `org:` and `app:` that each resource maps to its own attribute. The host writes no `Flicker.Provider` code. The spec also closes two gaps in `Flicker.select/1` and `Flicker.palette/1` that a host needs whichever way global search is built: preselected facet pills, and Backspace removing the last pill.

The motivating host is an operator console (its ADR-067) that today hand-writes `MyAppWeb.RecordSearch` and `MyAppWeb.OpsSearch` (515 lines): one `ilike` filter, reference parser, sort, and href per kind, plus a federating provider. It wants GitHub-style global search across every organisation and app the operator can read, opening with `org:<current> app:<current>` pills.

## Scope

- `Flicker.Searchable`, a Spark DSL extension for Ash resources, with a `searchable` section (options and entities below).
- `Flicker.Searchable.Info`, introspection over that section.
- `Flicker.Searchable.Provider`, a federated `Flicker.Provider`. Used directly as `{Flicker.Searchable.Provider, opts}` or through `use Flicker.Searchable.Provider, opts`, which defines `search/2`, `fetch/2`, and `facets/0` on the host's module.
- `default_facets` attr on `Flicker.select/1` and `Flicker.palette/1`.
- Backspace in an empty `Flicker.select/1` / `Flicker.palette/1` input removes the last chip, then the last facet pill. A new `remove_last` component event carries it.
- A committed related-record facet pill shows the record's label, not its id.
- A related-record facet (`Flicker.Facet` `:related`) accepts `:read_action`.
- Takeover at every layer ([ADR-015](../adrs/adr-015-searchable-resources-with-layered-takeover.md)): `search_action` per resource, overridable provider callbacks, and provider-side presentation. Section 6.
- A `guides/global-search.md` guide, with searching across tenants as its own section. Section 7.

## Non-goals

- Full-text or trigram ranking. Matching is `contains` over declared fields, as `Flicker.Providers.AshResource` does today. A host that needs ranking points `read_action` at its own search action.
- Pages and other non-resource destinations. `Flicker.Providers.Routes` (Spec 011) covers routes; merging it into a searchable provider is an open question below.
- Commands or actions in the palette.
- Remembering a user's removed pills across palette opens.

## Design

### 1. The `searchable` DSL

```elixir
defmodule MyApp.Acceptance.ChangeRequest do
  use Ash.Resource,
    domain: MyApp.Acceptance,
    extensions: [Flicker.Searchable]

  searchable do
    group "Change requests"
    order 10
    icon "pencil-ruler"
    read_action :search
    match [:title]
    label fn cr -> "CR-#{cr.number} · #{cr.title}" end
    sublabel :state
    load app: :organisation
    sort number: :desc
    limit 5
    href {MyAppWeb.AcceptancePaths, :change_request_href, []}

    reference fn text ->
      case Regex.run(~r/\ACR-?(\d+)\z/i, text) do
        [_all, number] -> [number: String.to_integer(number)]
        nil -> nil
      end
    end

    scope :org, :organisation_id
    scope :app, :app_id
  end
end
```

Section options:

| Option | Type | Default | Meaning |
|---|---|---|---|
| `group` | string | short module name + "s" | Group heading, `Flicker.Result.group` |
| `order` | integer | `100` | Group order; lower first |
| `icon` | string | `nil` | `meta.icon`, for the host's `:option` slot |
| `match` | `[atom]` | `[]` | Fields the free text matches, case-insensitive `contains` |
| `label` | atom or `fn record -> String.t() end` | required | `Flicker.Result.label` |
| `sublabel` | atom or `fn/1` | `nil` | `Flicker.Result.sublabel` |
| `href` | `fn/1` or `{m, f, a}` | `nil` | `meta.href`, navigate-on-select |
| `search_action` | atom | `nil` | A read action that matches the text itself, given as `query_argument` (L1) |
| `query_argument` | atom | `:query` | The `search_action` argument that receives the text |
| `kind` | string | short name, underscored | The prefix of result values, unique within a provider |
| `search` | module | `nil` | A `Flicker.Searchable.Search` whose `query/3` applies the match (L1) |
| `read_action` | atom | primary read | The action every search read runs |
| `load` | any | `[]` | Loads for labels and hrefs |
| `sort` | any | `nil` | Order within the group |
| `limit` | pos_integer | provider's `:group_limit` (5) | Results in this group |

Entities:

- `reference parse` (repeatable). `parse` is `fn text -> nil | filter end`. A filter is anything `Ash.Query.do_filter/2` accepts: a keyword list, a map, or an `Ash.Expr`. A non-nil filter reads at most one record, which ranks first with `meta.exact: true`.
- `scope key, path` (one per key). `key` is a shared facet key the provider declares. `path` is an attribute (`:organisation_id`) or a relationship path ending in one (`[:app, :organisation_id]`).
- `scope key, argument: name`. The facet fills an argument of the search action instead of filtering a path. Each value gets its own read, and a resource whose argument is required and has no value is left out. The verifier rejects a scope with neither or both of `path` and `argument`, and an argument the search action does not take.

Spark lifts the anonymous functions into the resource module at compile time, as it does for Ash's own `fn` options. `href` as `{m, f, a}` (called as `apply(m, f, [record | a])`) is in this spec because a `fn` that calls `MyAppWeb.*` makes the domain module depend on the web module at compile time; see the objection in section 5.

`Flicker.Result.value` is `"<kind>:<primary key>"`, or `"<kind>:<tenant>:<primary key>"` for a resource with attribute multitenancy. Kind is the resource's `kind` option, or its short name, underscored (`change_request:…`). `fetch/2` reads each value back through the resource's primary read action, as the tenant the value names, and refuses a tenant other than a pinned `tenant`.

### 2. The federated provider

```elixir
defmodule MyAppWeb.GlobalSearch do
  use Flicker.Searchable.Provider,
    otp_app: :my_app,
    group_limit: 5,
    max_concurrency: 4,
    scopes: [
      org: [label: "Org", resource: MyApp.Tenancy.Organisation, search: [:name, :slug], option_label: :name],
      app: [
        label: "App",
        resource: MyApp.Tenancy.App,
        search: [:name, :slug],
        option_label: :name,
        read_action: :across_organisations
      ]
    ]
end
```

```heex
<Flicker.palette
  id="ops-search"
  source={MyAppWeb.GlobalSearch}
  actor={@current_operator}
  default_facets={[{:org, @organisation.id, @organisation.name}, {:app, @app.id, @app.name}]}
  open={@ops_search_open}
  on_close={:ops_search_closed}
  on_select={:ops_search_selected}
/>
```

`Flicker.palette/1` already takes facets from `source.facets/0` when `facets` is unset (`Flicker.FacetSuggest.resolve_facets/1`), so the host passes no `facets` attr.

Discovery, in precedence order: `:resources` (an explicit list), `:domains`, or `:otp_app` (its `:ash_domains` config). Only resources whose `Spark.extensions/1` include `Flicker.Searchable` are kept. Discovery runs per call; it is `Ash.Domain.Info.resources/1` plus a list filter. A later version can cache it in `:persistent_term` keyed by the provider module.

Per search call:

1. Collect scope facet values from `query.facets`, keeping only keys in `:scopes`. Repeated values for one key OR together.
2. Drop every resource that does not declare a `scope` for each active key. `app:x` never lists organisations or people that belong to no app.
3. Work out the tenants to read under (section 3), giving one job per `{resource, tenant}`.
4. Run the jobs with `Task.async_stream/3`, `:max_concurrency` (default `System.schedulers_online/0`), `:timeout` (default 5000 ms), `on_timeout: :kill_task`. Each job runs the `reference` reads (only when text is non-empty) and the match read, both with `actor:` and `tenant:`, both filtered by the resource's scope paths. A job that errors, is forbidden, or times out logs a warning and contributes nothing. One slow table never empties the palette.
5. Merge jobs of the same resource (several tenants), exact records first, then matches, capped at the group limit.
6. Rank groups by `{no exact hit?, order, group}`: a group holding an exact reference comes first, then `order`. This is ADR-067's rule in the host, made the default.

`facets/1` turns each `:scopes` entry into a `Flicker.Facet` with `type: :string`, `operators: [:eq]`, and `related: %{resource:, search:, option_label:, read_action:}`. Typing `org:acm` then suggests organisations through the existing related-facet search (Spec 003), as the actor.

### 3. Scope facets and multitenancy

A scope is declared twice: once on the provider (what the facet is called and how its values are suggested) and once per resource (which attribute it filters). The provider applies `%{"organisation_id" => %{"in" => values}}`, or the nested map for a path, with `Ash.Query.filter_input/2`, so scope filtering goes through the same policy-aware read as everything else.

The host's resources use attribute multitenancy on `organisation_id`. A read of such a resource needs a tenant unless its action says otherwise. Two ways to search across tenants:

- **A. One read per tenant.** The provider detects a scope whose path is the resource's `Ash.Resource.Info.multitenancy_attribute/1` and reads once per value of that facet, as that tenant. With `org:a` pinned this is one read per resource, through the resource's normal tenant-enforced action and its `organisation_id`-leading indexes. With no `org:` value the provider would first have to list the organisations the actor can read, then read every resource under each. Seven kinds across twenty organisations is 140 reads per keystroke.
- **B. A tenant-less action.** The resource names `read_action :search`, declared with `multitenancy :bypass_all` (The host's `App.across_organisations` does this today, its ADR-022). One read per resource. The resource's policies (AshGrant) must then scope rows to what the actor may read, because the tenant no longer does.

The provider implements this rule in `plan/2`:

- Tenant scope pinned to values, action enforces tenancy: A, one read per value.
- Tenant scope pinned, action is `:bypass`, `:bypass_all`, or `:allow_global`: one read with the `in` filter.
- Tenant scope not pinned, action enforces tenancy: skipped, unless the palette passes `tenant`.
- Tenant scope not pinned, action is tenant-less: B, one read.

`Flicker.Searchable.Verifiers.Tenancy` warns at compile time when an attribute-multitenant resource declares no scope on its multitenancy attribute. With an enforcing action it would never appear in an unscoped search. With a tenant-less one an `org:` pill would drop it rather than narrow it. A resource with a tenant scope and an enforcing action is searched only while `org:` is pinned, and the verifier stays quiet: that is a valid choice for a large table.

Scope filters are applied in every case, so a `:bypass_all` action read with `org:a` never returns another organisation's rows even if its policy is too broad.

### 4. Gaps in `Flicker.select/1` and `Flicker.palette/1` (0.1.0)

These are independent of section 1 to 3. A host-side provider needs them too.

#### 4a. Preselected facet pills

`Flicker.search/1` already turns an initial `text` attr into committed pills. `Flicker.select/1` and `Flicker.palette/1` had no equivalent: `Flicker.Components.Select`'s `committed` assign only filled from typing.

```heex
<Flicker.palette ... default_facets={[{:org, org.id, org.name}, {:app, app.id}]} />
```

- Entries are `{key, value}` or `{key, value, label}`, committed as `{key, :eq, value}`. A label shows on the pill in place of the raw value.
- A key that is not one of the resolved facets raises `ArgumentError` at render, matching `facet_trigger`'s fail-loud rule.
- `Flicker.Components.Select` adopts the list on mount and again whenever the list changes (compared with the last adopted list, the same edge detection `Flicker.Components.Palette` uses for `open`). A host re-render with the same list never restores a pill the user removed.
- In the palette the nested select is rendered only while the panel is open, so every open starts from `default_facets` again. GitHub's search resets to the current repository the same way.
- Typed values remain the parser's: a default value is not cast or validated. An enum facet's default should be the atom.

Rejected names: `committed` (internal vocabulary), `initial_facets` (wrong for the palette, which reapplies on every open), `preset_facets` (collides with `Flicker.Facet.Preset`).

#### 4b. Backspace removes the last pill

`.Nav` sent `remove_last_chip` only with `data-multiple="true"`. It now sends `remove_last` whenever the input is empty. `remove_last` removes the last selection chip if `multiple` has any, otherwise the last committed pill, then re-runs the search. Chips go first because they render nearer the caret than pills. `remove_last_chip` stays for compatibility. There is no opt-out attr. Spec 012 already gives `Flicker.search/1` this behaviour.

#### 4c. Related facet pills show the id

Picking `org:Acme` from a related-facet suggestion inserted `org:<uuid>`, and the pill then showed the uuid. `Flicker.FacetSuggest.related_suggestion/2` now carries `meta.facet_value: {key, value, label}`, and `Flicker.Components.Select` keeps a `facet_value_labels` map that `build_facet_pills/3` reads. `default_facets` labels go into the same map. `Flicker.search/1` has the same gap and is not changed yet.

#### 4e. An unloaded provider reports no facets

`Flicker.FacetSuggest.resolve_facets/1` checked `function_exported?(module, :facets, 0)` without loading the module. A palette whose `source` had not been loaded yet rendered with no facets on its first render, and `default_facets` then raised for an unknown key. It now calls `Code.ensure_loaded?/1` first. `Flicker.Provider`'s `facet_counts/3` check has the same pattern; it runs after a search has loaded the module, so it is left alone.

#### 4d. Related facets ignore the read action

The host's `App` can be listed across organisations only through `:across_organisations`. `Flicker.FacetSuggest.related_search/3` now passes `related.read_action` to `Flicker.Providers.AshResource`.

### 5. What stays in the host

- The provider module: one `use Flicker.Searchable.Provider` with discovery and scopes.
- `default_facets` per page, from the path's organisation and app.
- The palette markup and the open/close state (`MyAppWeb.OpsSearch.on_mount/4` today).
- Each resource's `searchable` block, including its reference regexes, label format, and href function.
- A tenant-less search action and the AshGrant rules that scope it.
- Indexes. `contains` over a body column scans the scoped rows, as ADR-067 notes.
- The `:option` slot that renders `meta.icon`.
- Pages from the sidebar (`OpsPath.nav_groups/2`), until a provider can merge another source.

What The host's `RecordSearch` does that this DSL does not express yet:

| Need | Where today | Proposed |
|---|---|---|
| Prefix match on `test_case_key` | `text_filter(:finding)` | `match [body: :contains, test_case_key: :starts_with]` |
| A bare number matches `number` | `text_filter(:change_request)` | Integer `match` fields compare equal when the text parses as an integer |
| ISO date matches `started_at` | `text_filter(:run)` | `read_action` with a `:query` argument; the provider passes the text when the action accepts one |
| `unnest(parts)` fragment | `text_filter(:session)` | Same: the action owns the fragment |
| `TestCase` reads `:current` with an `app_id` argument | `query(:test_case)` | `scope :app, argument: :app_id` (implemented) |
| `:unlinked` / `:except` on the record picker | `constrain/3` | Stays host-side: it is a picker, not global search |

### The strongest objection

Flicker would decide the query plan for every searchable table in the host: how many reads a keystroke costs, that matching is `contains`, how groups rank, and that one failing resource is dropped silently. Those are product decisions the host has already written down in ADR-067. A host-side behaviour (`@callback search(kind, text, opts)`) keeps them in the host, in plain Elixir that is easy to read and test. Its cost is the 515 lines that already work.

The DSL also puts web concerns into domain modules. `href` names a route and `icon` names a Lucide glyph; both belong to `MyAppWeb`, not `MyApp.Acceptance`. A `fn` that calls `MyAppWeb.AcceptancePaths` creates a compile-time dependency from the domain to the web layer. The `{m, f, a}` form avoids the compile-time dependency but not the conceptual one.

Counter-arguments:

- Ash already puts interface declarations on resources: `json_api do type "..." end` in AshJsonApi, `graphql do type ... end` in AshGraphql, and `admin do ... end` in AshAdmin, whose `table_columns` and labels are presentation. A `searchable` block follows that convention.
- Every escape hatch above routes back to Ash, not to Flicker code: a custom search action, a policy, an argument. The query plan stays declarative and overridable per resource.
- The tenancy rule in section 3 is the part a host is most likely to get wrong by hand, because forgetting the scope filter on a `:bypass_all` action leaks rows. Doing it once in Flicker, with tests, is the main argument for shipping it here.

### Alternatives

1. **Provider-side declarations.** The same section and entities, declared in the provider module per resource (`searchable MyApp.Acceptance.ChangeRequest do ... end`). Web concerns stay in `MyAppWeb`; resources are untouched. A resource used by two palettes can be presented twice. It loses the "any resource can be extended" property, and discovery becomes "listed in the provider".
2. **A host behaviour plus a Flicker merge helper.** Flicker ships only `Flicker.Providers.Merge` (concurrency, group limit, exact-first ranking, failure isolation) over N child providers. Each kind stays a hand-written `Flicker.Providers.AshResource` config or provider. Least new API. The host still writes the per-kind code and the tenancy rule.
3. **This spec.**

Ranked: 3, then 1, then 2. ADR-015 takes 3 and keeps a piece of each other: 1 survives as provider-side presentation (`present:`), and 2's merge helper survives as the public `plan/2`, `run/2`, and `rank/2` building blocks (section 6).

### 6. Taking over from the default

[ADR-015](../adrs/adr-015-searchable-resources-with-layered-takeover.md) decides that a host can replace any one part of the default and keep the rest. The layers, from least to most host code:

- **L0, declarations:** a `searchable` block per resource and one `use Flicker.Searchable.Provider`.
- **L1, one resource's query:** `search_action :search` names an Ash read action that takes the typed text as its `:query` argument. The provider runs it in place of `match` for that resource, with the same actor, tenant, and scope filters. This is where the host's date parsing and `unnest(parts)` fragment go. `search MyApp.Search.Sessions` names a module implementing `Flicker.Searchable.Search` (`query(ash_query, text, context) :: Ash.Query.t()`) for a match that is not an action.
- **L2, one provider rule:** the `use` macro defines `resources/1`, `plan/2`, `run/2`, `rank/3`, `to_result/3`, and `facets/0` as overridable callbacks of a `Flicker.Searchable.Provider` behaviour. A host that wants trigram-score ranking overrides `rank/2` alone:

  ```elixir
  defmodule MyAppWeb.GlobalSearch do
    use Flicker.Searchable.Provider, otp_app: :my_app, scopes: [...]

    @impl Flicker.Searchable.Provider
    def rank(groups, query, opts), do: groups |> super(query, opts) |> MyAppWeb.SearchRank.by_score(query)
  end
  ```

- **L3, full takeover:** the host writes its own `Flicker.Provider` (ADR-001), and may still call `Flicker.Searchable.Provider.plan/2`, `run/2`, and `rank/3`.

`plan/2` returns `%Flicker.Searchable.Job{resource:, action:, tenant:, text:, scopes:}` structs, and `run/2` returns one `%Flicker.Searchable.Group{resource:, label:, order:, exact:, matches:}` per resource. Both are structs so they can grow fields without breaking an L2 override. `to_result/3` receives the record, its group, and a context map with `:exact?` and `:opts`.

A search action's `:query` argument must accept `nil`, meaning no text filter. The provider passes `nil` for an empty input and for exact-reference reads, so one action serves both.

Presentation can be declared in the provider, keyed by resource, so web concerns stay in the web layer:

```elixir
use Flicker.Searchable.Provider,
  otp_app: :my_app,
  present: [
    {MyApp.Acceptance.ChangeRequest, icon: "pencil-ruler", href: {MyAppWeb.AcceptancePaths, :change_request_href, []}}
  ]
```

A provider-side value wins over the resource's. `present:` accepts `:group`, `:order`, `:icon`, `:label`, `:sublabel`, and `:href`, and any other key raises at compile time.

### 7. Documentation

A new `guides/global-search.md`, listed under Features in `mix.exs`, ships with the feature. The DSL is not done without it. Outline:

1. Marking a resource searchable: the `searchable` block, option by option.
2. Declaring the provider and adding the palette, with `default_facets` from the current page.
3. Exact references: writing a `reference` parser, and how ranking treats it.
4. Scope facets: declaring one on the provider and mapping it on each resource.
5. Searching across tenants. The decision table from ADR-015; a worked tenant-less search action with the policy that replaces tenant isolation; the two leak mistakes (a policy that relied on the tenant, and a custom L1 query that drops the scope filter); what the compile-time verifier reports; and a test a host copies to prove an actor in one tenant cannot find another tenant's record.
6. Taking over: L1 to L3 with one example each.
7. Performance: reads per keystroke, `:group_limit`, `:max_concurrency`, the indexes a scope filter wants, and when to move matching into an L1 action.

The spike branch carries a first draft of sections 1, 2, 4, 5, and 6.

## Acceptance criteria

Spike coverage is marked ✓.

- ✓ A resource with `extensions: [Flicker.Searchable]` compiles a `searchable` block with every option and both entities.
- ✓ `Flicker.Searchable.Provider.resources(domains: [Dev.Music])` returns only `Dev.Music.Album` and `Dev.Music.Artist`.
- ✓ Searching "Casey" returns an "Albums" group then an "Artists" group (`order` 10, 20), at most five results each.
- ✓ Each result carries the declared label, sublabel, `meta.icon`, `meta.href`, and a `"<kind>:<id>"` value.
- ✓ Typing an artist's whole name puts that artist first with `meta.exact`, and the "Artists" group ahead of "Albums".
- ✓ Reads run as the actor: a public actor sees no labelled artists; an `indie` actor sees indie artists.
- ✓ `genre:<id>` narrows artists through `genre_id` and albums through `[:artist, :genre_id]`.
- ✓ `facets/0` returns the `genre` scope as a related facet over `Dev.Music.Genre`.
- ✓ `fetch/2` resolves values of two kinds in one call.
- ✓ A palette with `default_facets={[{:genre, id, "Rock"}]}` opens with a "Rock" pill and scopes results to it.
- ✓ Removing that pill with its X, or `remove_last` with an empty input, widens the search; `remove_last` with text in the input keeps it.
- ✓ Closing and reopening the palette restores the default pill.
- A resource whose read raises or exceeds `:timeout` is left out and the other groups still render.
- ✓ A `default_facets` key that is not a resolved facet raises `ArgumentError` naming the key.
- ✓ A related-facet pick shows the related record's label on the pill, not its id.
- ✓ Backspace's `remove_last` removes chips before pills in a `multiple` select with facets.
- ✓ `scope :app, argument: :app_id` leaves the resource out with no `app:` value, passes each value to the action in its own read, and the verifier rejects an argument the action does not take.
- ✓ A tenant-less `search_action` finds notes in every organisation the actor belongs to and none in others, receives the text as `:query`, and serves exact-reference reads with `query: nil`.
- ✓ `org:` pinned on a tenant-less action plans one job with no tenant, and narrows results; pinned to an organisation the actor is not in, it returns nothing.
- ✓ A tenant-enforcing action is skipped with no `org:` pill, reads once per pinned organisation as that tenant, and its policy refuses an organisation the actor is not in.
- ✓ A `search` module applies its own match in place of `match`.
- ✓ The verifier warns for each tenant-scope-less case, is quiet with a tenant scope, and rejects `search_action` with `search`.
- ✓ `Verifiers.Config` rejects unknown actions and fields, `search_action` with `read_action`, a `search_action` without its query argument, a scope with neither or both of a path and an argument, a bad scope path, and a composite primary key.
- ✓ With `tenant` pinned, a typed `org:` value for another tenant matches nothing, and a tenant-less action stays inside the pinned tenant.
- ✓ A raising or timed-out read is left out and logged with its resource.
- ✓ Several reads of one resource share the group limit instead of the first filling it.
- ✓ Two resources sharing a kind raise; a `kind` option keeps them apart.
- ✓ An L2 module overriding `rank/3`, `to_result/3`, or `resources/1` builds on `super`.
- ✓ `present:` overrides a resource's group, icon, and href, and an MFA href is called with the record first.

## Open questions

- Ship 4a to 4d as a 0.2.0 on their own, ahead of the extension? They are small, self-contained, and the host needs them regardless.
- Should `Flicker.Searchable.Provider` merge non-resource sources (`Flicker.Providers.Routes`, The host's pages) through an `extra_sources:` option, or should that be Spec 011's `Flicker.Providers.Merge`?
- `Task.async_stream/3` does not carry Ash's process context (`Ash.ProcessHelpers.get_context_for_transfer/1`) into the tasks. Use `Ash.ProcessHelpers.async/2`, or read sequentially when `:max_concurrency` is 1? Ecto's SQL sandbox follows `$callers`, so tests work either way.
- Reference collisions across apps: `CR-1` exists in every app. With no `app:` pill an exact reference can return one record per app. Should the group show the app in the sublabel by default, or should `reference` take a `scope_required: [:app]` option?
- A resource that does not declare an active scope is dropped. People (members) carry `organisation_id` but no `app_id`, so `app:x` hides every person. Is a per-scope `missing: :include` worth its complexity?
- Should the tenancy verifier's warnings become errors? Both cases it warns about are almost always mistakes, but an error would block a host that sets `tenant` on every palette on purpose.
