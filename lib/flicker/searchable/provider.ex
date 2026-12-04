if Code.ensure_loaded?(Ash) and Code.ensure_loaded?(Spark.Dsl.Extension) do
  defmodule Flicker.Searchable.Job do
    @moduledoc """
    One read a `Flicker.Searchable.Provider` plans: a resource, the tenant to
    read it as, the action to run, the trimmed text, and the scope facet values
    to filter by, and the action arguments an argument scope fills in.
    """

    @enforce_keys [:resource, :action]
    defstruct [:resource, :action, :tenant, text: "", scopes: %{}, arguments: %{}]

    @type t :: %__MODULE__{
            resource: module(),
            action: Ash.Resource.Actions.Read.t(),
            tenant: term(),
            text: String.t(),
            scopes: %{atom() => [term()]},
            arguments: %{atom() => term()}
          }
  end

  defmodule Flicker.Searchable.Group do
    @moduledoc """
    The records one resource contributed to a search: those an exact reference
    named, then the text matches, under the group's heading and order.
    """

    @enforce_keys [:resource, :label, :order]
    defstruct [:resource, :label, :order, exact: [], matches: []]

    @type t :: %__MODULE__{
            resource: module(),
            label: String.t(),
            order: integer(),
            exact: [struct()],
            matches: [struct()]
          }
  end

  defmodule Flicker.Searchable.Provider do
    @moduledoc """
    A federated `Flicker.Provider` over every resource that uses the
    `Flicker.Searchable` extension.

    A host declares one provider module and writes no search code:

        defmodule MyAppWeb.GlobalSearch do
          use Flicker.Searchable.Provider,
            otp_app: :my_app,
            scopes: [
              org: [label: "Org", resource: MyApp.Organisation, search: [:name], option_label: :name]
            ]
        end

        <Flicker.palette id="cmdk" source={MyAppWeb.GlobalSearch} actor={@current_user} ... />

    Resources come from `:resources`, `:domains`, or the `:otp_app`'s
    `:ash_domains`. Every read runs as `:actor`. A typed reference that a
    resource's `reference` parser recognises ranks that record first, and its
    group ahead of the rest; other groups follow `order`. Each group holds at most
    `:group_limit` results (default 5). Resources are read concurrently, up to
    `:max_concurrency` at a time, each within `:timeout` milliseconds; a resource
    whose read fails or times out is left out rather than failing the search.

    `:present` sets presentation per resource from the provider, overriding the
    resource's own `searchable` values: `present: [{MyApp.Ticket, icon: "ticket",
    href: {MyAppWeb.Paths, :ticket, []}}]`. It accepts `:group`, `:order`, `:icon`,
    `:label`, `:sublabel`, and `:href`.

    A module that `use`s this one can override any of `resources/1`, `plan/2`,
    `run/2`, `rank/2`, and `to_result/3`, and call `super` for the default.

    ## Tenancy

    A `scope` whose path is a resource's multitenancy attribute is its tenant
    scope. With values for it, a tenant-enforcing action reads once per value as
    that tenant, and a tenant-less action reads once, filtered to those values.
    Without values, a tenant-enforcing action is skipped unless `:tenant` is set,
    and a tenant-less one reads once. Every read is filtered by every active
    path scope. An argument scope instead passes each value to the search action
    in its own read, and a resource whose required argument has no value is
    left out.
    """

    @behaviour Flicker.Provider

    alias Flicker.{Facet, Query, Result}
    alias Flicker.Searchable.{Group, Info, Job, Scope}

    require Logger

    @default_group_limit 5
    @default_timeout 5_000
    @presentation [:group, :order, :icon, :label, :sublabel, :href]

    @doc "The searchable resources taking part. Defaults to `resources/1`."
    @callback resources(opts :: keyword()) :: [module()]

    @doc "The reads to run for a query. Defaults to `plan/2`."
    @callback plan(Query.t(), opts :: keyword()) :: [Job.t()]

    @doc "Runs the planned reads, one group per resource. Defaults to `run/2`."
    @callback run([Job.t()], opts :: keyword()) :: [Group.t()]

    @doc "Orders the groups and the records within them. Defaults to `rank/2`."
    @callback rank([Group.t()], Query.t()) :: [Group.t()]

    @doc "Turns one record into a result. Defaults to `to_result/3`."
    @callback to_result(record :: struct(), Group.t(), context :: map()) :: Result.t()

    @doc false
    defmacro __using__(config) do
      quote do
        @behaviour Flicker.Provider
        @behaviour Flicker.Searchable.Provider

        @flicker_searchable_config unquote(config)

        @doc "Searches every searchable resource. See `Flicker.Searchable.Provider`."
        @impl Flicker.Provider
        def search(query, opts),
          do:
            Flicker.Searchable.Provider.search_with(__MODULE__, query, Keyword.merge(@flicker_searchable_config, opts))

        @doc "Resolves values back to results. See `Flicker.Searchable.Provider`."
        @impl Flicker.Provider
        def fetch(values, opts),
          do:
            Flicker.Searchable.Provider.fetch_with(__MODULE__, values, Keyword.merge(@flicker_searchable_config, opts))

        @doc "The shared scope facets. See `Flicker.Searchable.Provider.facets/1`."
        @impl Flicker.Provider
        def facets, do: Flicker.Searchable.Provider.facets(@flicker_searchable_config)

        @impl Flicker.Searchable.Provider
        defdelegate resources(opts), to: Flicker.Searchable.Provider

        @impl Flicker.Searchable.Provider
        defdelegate plan(query, opts), to: Flicker.Searchable.Provider

        @impl Flicker.Searchable.Provider
        defdelegate run(jobs, opts), to: Flicker.Searchable.Provider

        @impl Flicker.Searchable.Provider
        defdelegate rank(groups, query), to: Flicker.Searchable.Provider

        @impl Flicker.Searchable.Provider
        defdelegate to_result(record, group, context), to: Flicker.Searchable.Provider

        defoverridable resources: 1, plan: 2, run: 2, rank: 2, to_result: 3
      end
    end

    @impl Flicker.Provider
    @doc "Searches every searchable resource for `query`, grouped and ranked. See the moduledoc."
    @spec search(Query.t(), keyword()) :: {:ok, [Result.t()]} | {:error, term()}
    def search(query, opts), do: search_with(__MODULE__, query, opts)

    @impl Flicker.Provider
    @doc "Resolves `\"<kind>:<id>\"` values back to results, one read per resource."
    @spec fetch([term()], keyword()) :: {:ok, [Result.t()]} | {:error, term()}
    def fetch(values, opts), do: fetch_with(__MODULE__, values, opts)

    @doc "Runs `search/2` through `module`'s callbacks, so a host's overrides apply."
    @spec search_with(module(), Query.t(), keyword()) :: {:ok, [Result.t()]}
    def search_with(module, %Query{} = query, opts) do
      opts = Keyword.put(opts, :resources, module.resources(opts))

      results =
        query
        |> module.plan(opts)
        |> module.run(opts)
        |> module.rank(query)
        |> Enum.flat_map(fn group ->
          Enum.map(
            group.exact ++ group.matches,
            &module.to_result(&1, group, %{exact?: &1 in group.exact, opts: opts})
          )
        end)

      {:ok, results}
    end

    @doc "Runs `fetch/2` through `module`'s callbacks."
    @spec fetch_with(module(), [term()], keyword()) :: {:ok, [Result.t()]}
    def fetch_with(module, values, opts) do
      by_kind = Map.new(module.resources(opts), &{kind(&1), &1})

      results =
        values
        |> Enum.map(&String.split(to_string(&1), ":", parts: 2))
        |> Enum.group_by(&List.first/1, &List.last/1)
        |> Enum.flat_map(fn {kind, ids} ->
          case Map.fetch(by_kind, kind) do
            {:ok, resource} -> fetch_resource(module, resource, ids, opts)
            :error -> []
          end
        end)

      {:ok, results}
    end

    @doc """
    The shared scope facets declared in `opts[:scopes]`, each a facet over a
    related resource so typing `org:acm` suggests organisations the actor can read.

    Each scope takes `:label`, `:resource`, `:search` (fields its suggestions
    match), `:option_label`, and `:read_action`.
    """
    @spec facets(keyword()) :: [Facet.t()]
    def facets(opts) do
      for {key, scope} <- Keyword.get(opts, :scopes, []) do
        Facet.new(
          key: key,
          label: scope[:label],
          type: :string,
          operators: [:eq],
          default_op: :eq,
          related: %{
            resource: Keyword.fetch!(scope, :resource),
            search: Keyword.get(scope, :search, []),
            option_label: Keyword.fetch!(scope, :option_label),
            read_action: scope[:read_action]
          }
        )
      end
    end

    @doc "The searchable resources `opts` names, from `:resources`, `:domains`, or `:otp_app`."
    @spec resources(keyword()) :: [module()]
    def resources(opts) do
      cond do
        resources = opts[:resources] ->
          resources

        domains = opts[:domains] ->
          domain_resources(domains)

        otp_app = opts[:otp_app] ->
          otp_app |> Application.get_env(:ash_domains, []) |> domain_resources()

        true ->
          raise ArgumentError,
                "Flicker.Searchable.Provider needs :resources, :domains, or :otp_app"
      end
      |> Enum.filter(&Info.searchable?/1)
    end

    @doc """
    Plans one `Flicker.Searchable.Job` per read: every resource that declares each
    active scope, under the tenants the moduledoc's tenancy rule gives it.
    """
    @spec plan(Query.t(), keyword()) :: [Job.t()]
    def plan(%Query{} = query, opts) do
      text = String.trim(query.text || "")
      scopes = scope_values(query, opts)

      opts
      |> resources()
      |> Enum.filter(fn resource -> Enum.all?(Map.keys(scopes), &Info.scope(resource, &1)) end)
      |> Enum.flat_map(fn resource ->
        action = search_action(resource)
        job = %Job{resource: resource, action: action, text: text, scopes: scopes}

        for tenant <- tenants(resource, action, scopes, opts),
            arguments <- argument_sets(resource, action, scopes) do
          %{job | tenant: tenant, arguments: arguments}
        end
      end)
    end

    # An argument scope fills one action argument per read, so each value is its
    # own read. A required argument with no value leaves the resource out.
    defp argument_sets(resource, action, scopes) do
      resource
      |> Info.searchable()
      |> Enum.filter(&match?(%Scope{argument: argument} when not is_nil(argument), &1))
      |> Enum.reduce_while([%{}], fn %Scope{key: key, argument: argument}, sets ->
        case Map.fetch(scopes, key) do
          {:ok, values} ->
            {:cont, for(set <- sets, value <- values, do: Map.put(set, argument, value))}

          :error ->
            if required_argument?(action, argument), do: {:halt, []}, else: {:cont, sets}
        end
      end)
    end

    defp required_argument?(action, name) do
      Enum.any?(action.arguments, &(&1.name == name and not &1.allow_nil? and is_nil(&1.default)))
    end

    @doc """
    Reads each job concurrently as `opts[:actor]`, then merges a resource's jobs
    into one `Flicker.Searchable.Group`, exact references first, capped at the
    group limit.
    """
    @spec run([Job.t()], keyword()) :: [Group.t()]
    def run(jobs, opts) do
      jobs
      |> Task.async_stream(&read_job(&1, opts),
        max_concurrency: Keyword.get(opts, :max_concurrency, System.schedulers_online()),
        timeout: Keyword.get(opts, :timeout, @default_timeout),
        on_timeout: :kill_task
      )
      |> Enum.flat_map(fn
        {:ok, read} -> [read]
        {:exit, reason} -> log_skip(:timeout, reason)
      end)
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.map(fn {resource, reads} -> group(resource, reads, opts) end)
    end

    @doc "Orders groups with an exact reference first, then by `order`, then by heading."
    @spec rank([Group.t()], Query.t()) :: [Group.t()]
    def rank(groups, _query), do: Enum.sort_by(groups, &{&1.exact == [], &1.order, &1.label})

    @doc """
    The `Flicker.Result` for `record` in `group`, with presentation from
    `:present` in `context.opts` or else the resource's `searchable` block.
    """
    @spec to_result(struct(), Group.t(), map()) :: Result.t()
    def to_result(record, %Group{resource: resource, label: group_label}, context) do
      opts = Map.get(context, :opts, [])

      %Result{
        value: "#{kind(resource)}:#{primary_key(record)}",
        label: record |> field(present(resource, :label, opts)) |> display(),
        sublabel: record |> field(present(resource, :sublabel, opts)) |> display(),
        group: group_label,
        meta: %{
          record: record,
          resource: resource,
          icon: present(resource, :icon, opts),
          exact: Map.get(context, :exact?, false),
          href: href(present(resource, :href, opts), record)
        }
      }
    end

    defp domain_resources(domains), do: Enum.flat_map(domains, &Ash.Domain.Info.resources/1)

    defp scope_values(%Query{facets: facets}, opts) do
      keys = opts |> Keyword.get(:scopes, []) |> Keyword.keys()

      facets
      |> Enum.filter(fn {key, _op, _value} -> key in keys end)
      |> Enum.group_by(fn {key, _op, _value} -> key end, fn {_key, _op, value} -> value end)
    end

    defp search_action(resource) do
      name = Info.option(resource, :search_action) || Info.option(resource, :read_action)

      if name,
        do: Ash.Resource.Info.action(resource, name),
        else: Ash.Resource.Info.primary_action!(resource, :read)
    end

    defp tenants(resource, action, scopes, opts) do
      tenant_values = tenant_scope_values(resource, scopes)
      enforces? = enforces_tenant?(resource, action)

      cond do
        tenant_values && enforces? -> tenant_values
        tenant_values -> [nil]
        enforces? and is_nil(opts[:tenant]) -> []
        true -> [opts[:tenant]]
      end
    end

    defp tenant_scope_values(resource, scopes) do
      with :attribute <- Ash.Resource.Info.multitenancy_strategy(resource),
           attribute when not is_nil(attribute) <-
             Ash.Resource.Info.multitenancy_attribute(resource),
           {_key, values} <-
             Enum.find(scopes, fn {key, _values} ->
               match?(%Scope{path: [^attribute]}, Info.scope(resource, key))
             end) do
        values
      else
        _no_tenant_scope -> nil
      end
    end

    defp enforces_tenant?(resource, action) do
      Ash.Resource.Info.multitenancy_strategy(resource) == :attribute and
        not Ash.Resource.Info.multitenancy_global?(resource) and
        action.multitenancy in [nil, :enforce]
    end

    defp read_job(%Job{resource: resource} = job, opts) do
      limit =
        Info.option(resource, :limit) || Keyword.get(opts, :group_limit, @default_group_limit)

      exact = if job.text == "", do: [], else: exact(job, opts)

      matches =
        job
        |> base_query(job.text, opts)
        |> text_filter(job, opts)
        |> apply_sort(Info.option(resource, :sort))
        |> Ash.Query.limit(limit)
        |> read(job, opts)

      {resource, exact, matches}
    end

    defp exact(%Job{resource: resource} = job, opts) do
      resource
      |> Info.references()
      |> Enum.flat_map(fn %{parse: parse} ->
        case parse.(job.text) do
          nil ->
            []

          filter ->
            job
            |> base_query(nil, opts)
            |> Ash.Query.do_filter(filter)
            |> Ash.Query.limit(1)
            |> read(job, opts)
        end
      end)
    end

    # A search action matches the text itself, so it gets the text as `:query`;
    # `nil` asks it for no text filter, as an exact-reference read needs.
    defp base_query(%Job{resource: resource, action: action} = job, text, opts) do
      args =
        if Info.option(resource, :search_action),
          do: Map.put(job.arguments, :query, blank_to_nil(text)),
          else: job.arguments

      resource
      |> Ash.Query.for_read(action.name, args, actor: opts[:actor], tenant: job.tenant)
      |> Ash.Query.load(Info.option(resource, :load))
      |> scope_filter(job)
    end

    defp blank_to_nil(text) when text in [nil, ""], do: nil
    defp blank_to_nil(text), do: text

    defp scope_filter(query, %Job{resource: resource, scopes: scopes}) do
      Enum.reduce(scopes, query, fn {key, values}, query ->
        case Info.scope(resource, key) do
          %Scope{path: nil} -> query
          %Scope{path: path} -> Ash.Query.filter_input(query, nest(path, %{"in" => values}))
        end
      end)
    end

    defp nest(path, leaf), do: path |> Enum.reverse() |> Enum.reduce(leaf, &%{to_string(&1) => &2})

    defp text_filter(query, %Job{text: ""}, _opts), do: query

    defp text_filter(query, %Job{resource: resource, text: text} = job, opts) do
      cond do
        Info.option(resource, :search_action) ->
          query

        module = Info.option(resource, :search) ->
          module.query(query, text, %{resource: resource, actor: opts[:actor], tenant: job.tenant})

        true ->
          match_filter(query, Info.option(resource, :match), text)
      end
    end

    defp match_filter(query, [], _text), do: query

    defp match_filter(query, fields, text) do
      pattern = Ash.CiString.new(text)

      Ash.Query.filter_input(query, %{
        "or" => Enum.map(fields, &%{to_string(&1) => %{"contains" => pattern}})
      })
    end

    defp apply_sort(query, nil), do: query
    defp apply_sort(query, sort), do: Ash.Query.sort(query, sort)

    defp read(query, %Job{resource: resource, tenant: tenant}, opts) do
      case Ash.read(query, actor: opts[:actor], tenant: tenant) do
        {:ok, records} -> records
        {:error, reason} -> log_skip(resource, reason)
      end
    end

    defp log_skip(resource, reason) do
      Logger.warning("Flicker.Searchable skipped #{inspect(resource)}: #{inspect(reason)}")
      []
    end

    defp group(resource, reads, opts) do
      limit =
        Info.option(resource, :limit) || Keyword.get(opts, :group_limit, @default_group_limit)

      exact = reads |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq()
      matches = reads |> Enum.flat_map(&elem(&1, 2)) |> Enum.reject(&(&1 in exact))

      %Group{
        resource: resource,
        label: present(resource, :group, opts) || Info.group(resource),
        order: present(resource, :order, opts),
        exact: exact,
        matches: Enum.take(matches, max(limit - length(exact), 0))
      }
    end

    defp fetch_resource(module, resource, ids, opts) do
      [primary_key] = Ash.Resource.Info.primary_key(resource)
      job = %Job{resource: resource, action: search_action(resource), tenant: opts[:tenant]}
      group = group(resource, [], opts)

      job
      |> base_query(nil, opts)
      |> Ash.Query.filter_input(%{to_string(primary_key) => %{"in" => ids}})
      |> read(job, opts)
      |> Enum.map(&module.to_result(&1, group, %{exact?: false, opts: opts}))
    end

    defp present(resource, key, opts) when key in @presentation do
      with {^resource, overrides} <-
             opts |> Keyword.get(:present, []) |> List.keyfind(resource, 0),
           {:ok, value} <- Keyword.fetch(overrides, key) do
        value
      else
        _no_override -> Info.option(resource, key)
      end
    end

    defp kind(resource), do: resource |> Module.split() |> List.last() |> Macro.underscore()

    defp primary_key(record) do
      [primary_key] = Ash.Resource.Info.primary_key(record.__struct__)
      Map.fetch!(record, primary_key)
    end

    defp href(nil, _record), do: nil
    defp href(fun, record) when is_function(fun, 1), do: fun.(record)
    defp href({module, function, args}, record), do: apply(module, function, [record | args])

    defp field(_record, nil), do: nil
    defp field(record, fun) when is_function(fun, 1), do: fun.(record)
    defp field(record, attribute) when is_atom(attribute), do: Map.get(record, attribute)

    defp display(nil), do: nil
    defp display(value), do: to_string(value)
  end
end
