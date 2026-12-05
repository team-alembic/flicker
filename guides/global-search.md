# Global search

> Draft for [Spec 025](https://github.com/team-alembic/flicker/blob/main/docs/specs/spec-025-searchable-resources.md). The API below is the spike's, and parts of it may change before release.

`Flicker.Searchable` marks Ash resources searchable, and `Flicker.Searchable.Provider` searches all of them from one `Flicker.palette/1`. The host declares which resources take part and how each one is matched and shown. It writes no `Flicker.Provider` of its own.

## Marking a resource searchable

Add the extension and a `searchable` block:

```elixir
defmodule MyApp.Acceptance.ChangeRequest do
  use Ash.Resource,
    domain: MyApp.Acceptance,
    data_layer: AshPostgres.DataLayer,
    extensions: [Flicker.Searchable]

  searchable do
    group "Change requests"
    order 10
    icon "pencil-ruler"
    match [:title]
    label fn change_request -> "CR-#{change_request.number} · #{change_request.title}" end
    sublabel :state
    sort number: :desc
    href fn change_request -> "/change-requests/#{change_request.number}" end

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

| Option | Meaning |
|---|---|
| `group` | The heading the resource's results appear under. Defaults to the module's short name, pluralised. |
| `kind` | The prefix of the resource's result values. Defaults to the short name, underscored. Two resources in one provider must not share a kind. |
| `order` | Group order; lower comes first. Defaults to 100. |
| `icon` | Carried as `meta.icon` for your `:option` slot to render. |
| `match` | Fields the typed text matches, case-insensitively, as a substring. |
| `label`, `sublabel` | A field name, or a function of the record. |
| `href` | A function of the record. The palette navigates there on select. |
| `read_action` | The read action every search runs. Defaults to the primary read. Not set together with `search_action`. |
| `load`, `sort`, `limit` | Loads for labels and hrefs, the order within the group, and the group's size. |

`reference` parses the typed text as an exact reference to one record. It returns `nil` when the text is not one, or a filter naming the record. That record comes first in its group, with `meta.exact` set, and its group moves to the top of the palette.

`scope` maps a shared facet, declared on the provider, to this resource's own attribute or relationship path. See [Scope facets](#scope-facets).

## Declaring the provider

One module per palette:

```elixir
defmodule MyAppWeb.GlobalSearch do
  use Flicker.Searchable.Provider,
    otp_app: :my_app,
    scopes: [
      org: [label: "Org", resource: MyApp.Tenancy.Organisation, search: [:name], option_label: :name],
      app: [label: "App", resource: MyApp.Tenancy.App, search: [:name], option_label: :name, read_action: :search]
    ]
end
```

The provider finds resources through `:otp_app` (its `:ash_domains`), `:domains`, or an explicit `:resources` list, and keeps the ones that use `Flicker.Searchable`. `:group_limit` (default 5), `:max_concurrency`, and `:timeout` tune how it reads them. `:scope_value_limit` (default 10) caps the values one scope facet contributes. An unknown option raises at compile time.

A resource whose read raises or times out is left out of the results and logged with its name. Invalid input, such as a malformed `org:` value, logs at debug level.

A result's value is `"<kind>:<primary key>"`, or `"<kind>:<tenant>:<primary key>"` for a resource with attribute multitenancy. `fetch/2` reads a value back through the resource's primary read action, as that tenant.

Render the palette with it as the `source`:

```heex
<Flicker.palette
  id="global-search"
  source={MyAppWeb.GlobalSearch}
  actor={@current_user}
  default_facets={[{:org, @organisation.id, @organisation.name}, {:app, @app.id, @app.name}]}
  open={@search_open}
  on_close={:search_closed}
  on_select={:search_selected}
/>
```

The palette reads the scope facets from `MyAppWeb.GlobalSearch.facets/0`, so it needs no `facets` attr. `default_facets` opens the palette scoped to the current page, as `org:` and `app:` pills. The user removes a pill with its ✕, or with Backspace in the empty input, to search wider. Each time the palette opens, the pills are back.

## Scope facets

A scope is declared in two places. The provider's `:scopes` says what the facet is called and how its values are suggested: typing `org:acm` searches `MyApp.Tenancy.Organisation` as the actor. Each resource's `scope` says which of its fields the facet filters:

```elixir
# MyApp.Acceptance.ChangeRequest
scope :org, :organisation_id
scope :app, :app_id

# MyApp.Tenancy.Member, which belongs to an organisation but to no app
scope :org, :organisation_id
```

A path can cross a relationship: `scope :org, [:app, :organisation_id]`.

A scope can fill an argument of the search action instead of filtering a field. Use this when the action needs the value itself, such as a read that returns the latest version of each record in one app:

```elixir
actions do
  read :current do
    argument :app_id, :uuid, allow_nil?: false
    # ...
  end
end

searchable do
  read_action :current
  scope :app, argument: :app_id
end
```

Each `app:` value gets its own read. While the argument is required and no `app:` pill is in place, the resource is left out.

While a scope facet is active, a resource that does not declare that scope is left out. With an `app:` pill in place, members drop out of the results, because a member belongs to no app.

## Searching across tenants

With attribute multitenancy, every read of a resource names a tenant, unless its action says otherwise. A global search reads many tenants at once, so each searchable resource needs a rule for how it is read. `Flicker.Searchable.Provider` treats a scope whose path is the resource's multitenancy attribute as the tenant scope, and reads as follows:

| Tenant scope has values | Search action's `multitenancy` | Reads |
|---|---|---|
| Yes (`org:a org:b`) | `:enforce`, the default | One per value, as that tenant |
| Yes | `:bypass`, `:bypass_all`, or `:allow_global` | One, filtered to those values |
| No | `:enforce` | None: the resource is skipped |
| No | `:bypass`, `:bypass_all`, or `:allow_global` | One, filtered by the other scopes |

The scope filter is applied to every read in every row. A tenant-less read with `org:a` in place never returns another organisation's rows.

A typed scope value counts only when the actor can read it from the scope's `:resource`. A palette that passes `tenant` keeps every search inside that tenant: a typed `org:` value for another tenant matches nothing, and a tenant-less action is filtered to the pinned tenant. When several reads of one resource run, one per tenant or per argument value, their rows merge by the resource's `sort`, or alternate when it has none.

### A search action without a tenant

To search every organisation the user can see when no `org:` pill is in place, give the resource a tenant-less read action and point `searchable` at it:

```elixir
actions do
  read :search do
    multitenancy :bypass_all
  end
end

searchable do
  read_action :search
  # ...
end

policies do
  policy action(:search) do
    authorize_if expr(exists(organisation.memberships, user_id == ^actor(:id)))
  end
end
```

`multitenancy :bypass_all` drops the tenant from the read, so the tenant no longer isolates organisations from each other. The policy does that now. Write the policy before you add the action, and test it (see below).

`Flicker.Searchable.Verifiers.Config` rejects a block that names an action, field, argument, or scope path the resource lacks, or a resource with a composite primary key. `Flicker.Searchable.Verifiers.Tenancy` warns about a searchable, attribute-multitenant resource that declares no `scope` on its multitenancy attribute. With a tenant-enforcing action, a global search would skip it unless the palette passes `tenant`. With a tenant-less one, an `org:` pill would leave it out instead of narrowing it. A resource with a tenant scope and only a tenant-enforcing action is searched only while `org:` is pinned. Choose that for a table too large to search across every organisation.

### Two ways to leak another tenant's rows

- A policy written for a tenant-scoped action, such as `authorize_if actor_present()`, is safe only while the tenant filters the rows. Reused on a `:bypass_all` action, it authorises every organisation's rows. Give the search action its own policy that names the organisations the actor belongs to.
- A custom query for one resource that builds its own `Ash.Query` and leaves out the scope filters. Let the provider apply scopes, and keep custom matching inside the search action.

Both look like working search in development, where one organisation usually holds all the data.

### Testing that tenants stay apart

Copy this test for each searchable, multitenant resource. It needs two organisations and a user in only one of them:

```elixir
test "a user in one organisation cannot find another organisation's change request" do
  acme = organisation!("Acme")
  globex = organisation!("Globex")
  alice = member!(acme)
  change_request!(globex, title: "Quarterly report")

  for text <- ["Quarterly", "org:#{globex.id} Quarterly"] do
    query = Flicker.Query.parse(text, MyAppWeb.GlobalSearch.facets())
    {:ok, results} = MyAppWeb.GlobalSearch.search(query, actor: alice)

    refute Enum.any?(results, &(&1.label =~ "Quarterly"))
  end
end
```

The second search pins `org:` to the other organisation, which reads with that organisation as the tenant. The policy on the tenant-enforced action must refuse it too.

## Taking over from the defaults

Each part of the default search can be replaced on its own.

### One resource's match

`search_action` names a read action that matches the text itself. It receives the text as its `:query` argument, or the argument `query_argument` names, and `nil` when there is none, so the same action serves an empty palette and exact-reference reads:

```elixir
actions do
  read :search do
    multitenancy :bypass_all
    argument :query, :string, allow_nil?: true
    filter expr(is_nil(^arg(:query)) or fragment("? % ?", title, ^arg(:query)))
  end
end

searchable do
  search_action :search
  # ...
end
```

The provider still applies the scope filters, the actor, and the tenant. When the match cannot be an action, `search MyApp.Search.Sessions` names a module implementing `Flicker.Searchable.Search`, whose `query/3` adds the match to the query it is given.

### One provider rule

The module that `use`s `Flicker.Searchable.Provider` can override `resources/1`, `plan/2`, `run/2`, `rank/3`, and `to_result/3`, and call `super` for the default:

```elixir
defmodule MyAppWeb.GlobalSearch do
  use Flicker.Searchable.Provider, otp_app: :my_app, scopes: [...]

  @impl Flicker.Searchable.Provider
  def rank(groups, query, opts), do: groups |> super(query, opts) |> MyAppWeb.SearchRank.by_score(query)
end
```

`plan/2` returns `Flicker.Searchable.Job` structs and `run/2` returns `Flicker.Searchable.Group` structs, so an override reads and returns named fields.

### Presentation from the web layer

`present:` sets a resource's `group`, `order`, `icon`, `label`, `sublabel`, or `href` from the provider, and wins over the resource's own block. Any other key raises at compile time. Keep paths and icons out of domain modules this way:

```elixir
use Flicker.Searchable.Provider,
  otp_app: :my_app,
  present: [{MyApp.Acceptance.ChangeRequest, icon: "pencil-ruler", href: {MyAppWeb.Paths, :change_request, []}}]
```

An `{module, function, args}` href is called with the record first.

### The whole provider

A host can write its own `Flicker.Provider` instead, as the [providers guide](providers.md) describes, and still call `Flicker.Searchable.Provider.plan/2`, `run/2`, and `rank/3`.

## See also

- [Command palette](command-palette.md): the palette's open and close state, and `meta.href` navigation.
- [Faceted search](faceted-search.md): how facet pills are typed, committed, and removed.
- [Providers](providers.md): writing a provider by hand, when the defaults here do not fit.
