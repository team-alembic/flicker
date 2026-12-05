---
status: proposed # proposed | accepted | superseded by adr-NNN
date: 2026-12-04
---

# ADR-015: Flicker ships a `searchable` resource DSL and a federated provider, and every layer of it can be taken over by the host

## Context

[Spec 025](../specs/spec-025-searchable-resources.md) asks for global ⌘K search across every organisation and app an actor can read, declared rather than coded. The motivating host hand-writes one `Flicker.Provider` per palette today: an `ilike` filter, a reference parser, a sort, and an href per kind, then a federating provider that ranks exact references first. Every Ash host that wants a global palette writes the same module.

Three forces pull against each other.

- Hosts want a default that works from declarations alone. Federation, per-group limits, concurrency, exact-first ranking, and failure isolation are the same in every host.
- Hosts own their query plan. How many reads a keystroke costs, whether text matching is `contains` or trigram, and how groups rank are product decisions. The motivating host recorded its own in an ADR. A library default that cannot be replaced piece by piece forces a host that disagrees on one rule to throw away all of it.
- Searching across tenants is easy to get wrong. With attribute multitenancy, a read either names one tenant or runs a tenant-less action. A tenant-less action read without the scope filter, or with a policy that relied on the tenant for isolation, returns other tenants' rows. Both mistakes look like working search in development, where one tenant holds all the data.

[ADR-001](./adr-001-two-tier-provider-architecture.md) already sets the pattern for single-resource pickers: declarative config by default, `Flicker.Provider` as the escape hatch. This ADR extends it to federated search, with more than two tiers. A host that dislikes one rule should replace that rule and keep the rest.

## Decision

Flicker ships `Flicker.Searchable`, a Spark DSL extension for Ash resources, and `Flicker.Searchable.Provider`, a federated provider over every resource that uses it. Each layer of the provider is a public, documented point the host can replace without forking the others.

### The layers

| Layer | The host writes | Flicker still owns |
|---|---|---|
| L0: declarations | A `searchable` block per resource and one `use Flicker.Searchable.Provider` | Everything below |
| L1: one resource's query | `search_action :search` on that resource: an Ash read action that takes the typed text as its `:query` argument | Federation, tenancy, ranking, results |
| L2: one provider rule | An override of one `Flicker.Searchable.Provider` callback in the host's provider module | The callbacks it did not override |
| L3: full takeover | Its own `Flicker.Provider`, optionally calling the public building blocks | Nothing |

L1 keeps a resource's custom matching in Ash, where policies, fragments, and indexes already live. `search_action` replaces `match` for that resource only. A resource can also name a module implementing `Flicker.Searchable.Search` when the match cannot be an action, such as a call to an external index. Both receive the same actor and tenant the provider would use.

L2 callbacks, each with a default the host can call through `super`:

- `resources(opts)`: which resources take part.
- `plan(query, opts)`: the reads to run, as `{resource, tenant, read_opts}` jobs. Tenancy lives here.
- `run(jobs, opts)`: how the jobs execute (concurrency, timeouts, failure handling).
- `rank(groups, query, opts)`: the order of groups and of records within them.
- `to_result(record, resource, context)`: the `Flicker.Result` for one record, including `meta.href`.
- `facets()`: the scope facets.

L3 is ADR-001's escape hatch, unchanged. The building blocks L2 uses (`Flicker.Searchable.Provider.plan/2`, `run/2`, `rank/3`) are public so an L3 provider can reuse them.

### Where declarations live

Facts about the data live on the resource: `match`, `reference`, `scope`, `search_action`, `load`, `sort`. Presentation can live on the resource (`label`, `sublabel`, `group`, `icon`, `href`) or in the provider module, keyed by resource. A provider-side value wins. A host that keeps web concerns out of its domain modules declares `href` and `icon` in its `MyAppWeb` provider. A host that prefers one place declares everything on the resource, as AshJsonApi and AshAdmin hosts already do.

`href` takes `fn record -> path end` or `{module, function, args}`. The MFA form adds no compile-time dependency from a domain module on a web module.

### Tenancy

A `scope` whose path is a resource's multitenancy attribute is the tenant scope. `plan/2` applies one rule:

| Tenant scope has values | Search action's `multitenancy` | Reads |
|---|---|---|
| Yes | `:enforce` | One per value, as that tenant |
| Yes | `:bypass`, `:bypass_all`, `:allow_global` | One, filtered `in` the values |
| No | `:enforce` | None. The resource is skipped |
| No | `:bypass`, `:bypass_all`, `:allow_global` | One, filtered by the other scopes |

A typed scope value counts only when the actor can read it from the scope's resource. A palette that passes `tenant` keeps the search inside that tenant, so a typed `org:` value for another tenant matches nothing. Scope filters are applied to every read, whatever the action's tenancy. A tenant-less action read with `org:a` never returns another organisation's rows, even when its policy is too broad.

A resource with a tenant scope and a tenant-enforcing search action takes part only while `org:` is pinned. That is a valid choice: a host may want a large table searched only inside one organisation. A resource with attribute multitenancy and no tenant scope is almost always a mistake, so `Flicker.Searchable.Verifiers.Tenancy` warns at compile time in both cases. With a tenant-enforcing action, a global search skips the resource unless the palette passes `tenant`. With a tenant-less action, an `org:` pill leaves it out instead of narrowing it. `Flicker.Searchable.Verifiers.Config` rejects a block that names an action, field, argument, or scope path the resource lacks, sets `search_action` with `search` or `read_action`, or sits on a resource with a composite primary key.

A search action receives the typed text as its `:query` argument, and `nil` when there is none. An exact-reference read passes `nil`, so one action serves both reads and the tenancy rule looks at one action per resource.

Flicker does not list an actor's tenants to fan out over. Reading every tenant the actor can see, then every resource under each, multiplies reads by tenants on every keystroke. A host that wants it overrides `plan/2`.

### Rejected alternatives

- A host-side behaviour only, with no DSL. It keeps every decision in the host, and every host writes the same federation code again.
- A DSL only, with no takeover below L3. One disagreement, such as trigram ranking, forces a host to drop the whole provider.
- Declarations in the provider module only. It keeps web concerns in the web layer but loses "mark any resource searchable", and a resource searched by two palettes is declared twice. It survives as the provider-side presentation override.
- A library-side tenant fan-out by default. It is correct, and it is a read count that grows with the tenants an operator can see. A host can still choose it through `plan/2`.

## Consequences

- An Ash host gets a global palette from one provider module and a block per resource.
- Flicker gains its first Spark extension. `spark` becomes a direct optional dependency, compiled only when present, following [ADR-006](./adr-006-core-depends-only-on-provider.md).
- The L2 callbacks are public API under semver. Changing `plan/2`'s job shape is a breaking change, so the job is a struct (`Flicker.Searchable.Job`), and so is a resource's contribution (`Flicker.Searchable.Group`).
- Matching quality is the host's to improve. The default `contains` scans the scoped rows of each table. Flicker documents L1 as the answer, and does not ship a search index.
- Tenancy is documented as its own guide section, with the table above, a worked tenant-less action and policy, the two leak mistakes, and a test a host can copy to prove one tenant cannot find another's records. Shipping the DSL without that guide is not done.
- [ADR-004](./adr-004-authorization-via-actor-and-policies.md) holds unchanged: every read runs as the actor. A tenant-less search action moves tenant isolation from the tenant to the policy, and the guide says so on the action's own example.
