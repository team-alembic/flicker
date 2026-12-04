if Code.ensure_loaded?(Ash) and Code.ensure_loaded?(Spark.Dsl.Extension) do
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

    A `scope` facet whose path is a resource's multitenancy attribute supplies the
    tenant: `org:a org:b` reads that resource once per organisation, as that
    tenant. With no value for it, the resource is read with `:tenant`, so its read
    action must accept that (a global or `multitenancy :bypass_all` action).
    """

    @behaviour Flicker.Provider

    alias Flicker.{Facet, Query, Result}
    alias Flicker.Searchable.{Info, Scope}

    require Logger

    @default_group_limit 5
    @default_timeout 5_000

    @doc false
    defmacro __using__(config) do
      quote do
        @behaviour Flicker.Provider

        @flicker_searchable_config unquote(config)

        @doc "Searches every searchable resource. See `Flicker.Searchable.Provider`."
        @impl Flicker.Provider
        def search(query, opts),
          do: Flicker.Searchable.Provider.search(query, Keyword.merge(@flicker_searchable_config, opts))

        @doc "Resolves values back to results. See `Flicker.Searchable.Provider`."
        @impl Flicker.Provider
        def fetch(values, opts),
          do: Flicker.Searchable.Provider.fetch(values, Keyword.merge(@flicker_searchable_config, opts))

        @doc "The shared scope facets. See `Flicker.Searchable.Provider.facets/1`."
        @impl Flicker.Provider
        def facets, do: Flicker.Searchable.Provider.facets(@flicker_searchable_config)
      end
    end

    @impl true
    @doc "Searches every searchable resource for `query`, grouped and ranked. See the moduledoc."
    @spec search(Query.t(), keyword()) :: {:ok, [Result.t()]} | {:error, term()}
    def search(%Query{} = query, opts) do
      text = String.trim(query.text || "")
      scope_values = scope_values(query, opts)

      results =
        opts
        |> resources()
        |> Enum.filter(&in_scope?(&1, scope_values))
        |> Enum.flat_map(fn resource ->
          Enum.map(tenants(resource, scope_values, opts), &{resource, &1})
        end)
        |> Task.async_stream(&read_group(&1, text, scope_values, opts),
          max_concurrency: Keyword.get(opts, :max_concurrency, System.schedulers_online()),
          timeout: Keyword.get(opts, :timeout, @default_timeout),
          on_timeout: :kill_task
        )
        |> Enum.flat_map(fn
          {:ok, group} -> [group]
          {:exit, reason} -> log_skip(:timeout, reason)
        end)
        |> merge_tenants(opts)
        |> rank()
        |> Enum.flat_map(fn {resource, exact, matches} ->
          Enum.map(exact ++ matches, &to_result(&1, resource, exact))
        end)

      {:ok, results}
    end

    @impl true
    @doc "Resolves `\"<kind>:<id>\"` values back to results, one read per resource."
    @spec fetch([term()], keyword()) :: {:ok, [Result.t()]} | {:error, term()}
    def fetch(values, opts) do
      by_kind = Map.new(resources(opts), &{kind(&1), &1})

      results =
        values
        |> Enum.map(&String.split(to_string(&1), ":", parts: 2))
        |> Enum.group_by(&List.first/1, &List.last/1)
        |> Enum.flat_map(fn {kind, ids} ->
          case Map.fetch(by_kind, kind) do
            {:ok, resource} -> fetch_resource(resource, ids, opts)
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

    defp domain_resources(domains), do: Enum.flat_map(domains, &Ash.Domain.Info.resources/1)

    defp scope_values(%Query{facets: facets}, opts) do
      keys = opts |> Keyword.get(:scopes, []) |> Keyword.keys()

      facets
      |> Enum.filter(fn {key, _op, _value} -> key in keys end)
      |> Enum.group_by(fn {key, _op, _value} -> key end, fn {_key, _op, value} -> value end)
    end

    # A resource that cannot be narrowed by an active scope is left out: `app:x`
    # never lists records that belong to no app at all.
    defp in_scope?(resource, scope_values), do: Enum.all?(Map.keys(scope_values), &Info.scope(resource, &1))

    defp tenants(resource, scope_values, opts) do
      with :attribute <- Ash.Resource.Info.multitenancy_strategy(resource),
           attribute when not is_nil(attribute) <-
             Ash.Resource.Info.multitenancy_attribute(resource),
           {_key, values} <-
             Enum.find(scope_values, fn {key, _values} ->
               tenant_scope?(resource, key, attribute)
             end) do
        values
      else
        _not_tenant_scoped -> [Keyword.get(opts, :tenant)]
      end
    end

    defp tenant_scope?(resource, key, attribute), do: match?(%Scope{path: [^attribute]}, Info.scope(resource, key))

    defp read_group({resource, tenant}, text, scope_values, opts) do
      limit = group_limit(resource, opts)
      read_opts = [actor: opts[:actor], tenant: tenant]

      exact = if text == "", do: [], else: exact(resource, text, scope_values, read_opts)

      matches =
        resource
        |> base_query(scope_values, read_opts)
        |> text_filter(Info.option(resource, :match), text)
        |> apply_sort(Info.option(resource, :sort))
        |> Ash.Query.limit(limit)
        |> read(resource, read_opts)

      {resource, exact, matches}
    end

    defp exact(resource, text, scope_values, read_opts) do
      resource
      |> Info.references()
      |> Enum.flat_map(fn %{parse: parse} ->
        case parse.(text) do
          nil ->
            []

          filter ->
            resource
            |> base_query(scope_values, read_opts)
            |> Ash.Query.do_filter(filter)
            |> Ash.Query.limit(1)
            |> read(resource, read_opts)
        end
      end)
    end

    defp base_query(resource, scope_values, read_opts) do
      action =
        Info.option(resource, :read_action) ||
          Ash.Resource.Info.primary_action!(resource, :read).name

      resource
      |> Ash.Query.for_read(action, %{}, read_opts)
      |> Ash.Query.load(Info.option(resource, :load))
      |> scope_filter(resource, scope_values)
    end

    defp scope_filter(query, resource, scope_values) do
      Enum.reduce(scope_values, query, fn {key, values}, query ->
        %Scope{path: path} = Info.scope(resource, key)
        Ash.Query.filter_input(query, nest(path, %{"in" => values}))
      end)
    end

    defp nest(path, leaf), do: path |> Enum.reverse() |> Enum.reduce(leaf, &%{to_string(&1) => &2})

    defp text_filter(query, _fields, ""), do: query
    defp text_filter(query, [], _text), do: query

    defp text_filter(query, fields, text) do
      pattern = Ash.CiString.new(text)

      Ash.Query.filter_input(query, %{
        "or" => Enum.map(fields, &%{to_string(&1) => %{"contains" => pattern}})
      })
    end

    defp apply_sort(query, nil), do: query
    defp apply_sort(query, sort), do: Ash.Query.sort(query, sort)

    defp read(query, resource, read_opts) do
      case Ash.read(query, read_opts) do
        {:ok, records} -> records
        {:error, reason} -> log_skip(resource, reason)
      end
    end

    defp log_skip(resource, reason) do
      Logger.warning("Flicker.Searchable skipped #{inspect(resource)}: #{inspect(reason)}")
      []
    end

    # One resource read under several tenants is still one group.
    defp merge_tenants(groups, opts) do
      groups
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.map(fn {resource, parts} ->
        limit = group_limit(resource, opts)
        exact = parts |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq()
        matches = parts |> Enum.flat_map(&elem(&1, 2)) |> Enum.reject(&(&1 in exact))
        {resource, exact, Enum.take(matches, max(limit - length(exact), 0))}
      end)
    end

    defp group_limit(resource, opts),
      do: Info.option(resource, :limit) || Keyword.get(opts, :group_limit, @default_group_limit)

    defp rank(groups) do
      Enum.sort_by(groups, fn {resource, exact, _matches} ->
        {exact == [], Info.option(resource, :order), Info.group(resource)}
      end)
    end

    defp fetch_resource(resource, ids, opts) do
      [primary_key] = Ash.Resource.Info.primary_key(resource)

      resource
      |> base_query(%{}, actor: opts[:actor], tenant: opts[:tenant])
      |> Ash.Query.filter_input(%{to_string(primary_key) => %{"in" => ids}})
      |> read(resource, actor: opts[:actor], tenant: opts[:tenant])
      |> Enum.map(&to_result(&1, resource, []))
    end

    defp to_result(record, resource, exact) do
      href = Info.option(resource, :href)

      %Result{
        value: "#{kind(resource)}:#{primary_key(record)}",
        label: record |> field(Info.option(resource, :label)) |> display(),
        sublabel: record |> field(Info.option(resource, :sublabel)) |> display(),
        group: Info.group(resource),
        meta: %{
          record: record,
          resource: resource,
          icon: Info.option(resource, :icon),
          exact: record in exact,
          href: href && href.(record)
        }
      }
    end

    defp kind(resource), do: resource |> Module.split() |> List.last() |> Macro.underscore()

    defp primary_key(record) do
      [primary_key] = Ash.Resource.Info.primary_key(record.__struct__)
      Map.fetch!(record, primary_key)
    end

    defp field(_record, nil), do: nil
    defp field(record, fun) when is_function(fun, 1), do: fun.(record)
    defp field(record, attribute) when is_atom(attribute), do: Map.get(record, attribute)

    defp display(nil), do: nil
    defp display(value), do: to_string(value)
  end
end
