if Code.ensure_loaded?(Ash) and Code.ensure_loaded?(Spark.Dsl.Extension) do
  defmodule Flicker.Searchable.Job do
    @moduledoc """
    One read a `Flicker.Searchable.Provider` plans: a resource, the tenant to
    read it as, the action to run, the trimmed text, the scope facet values to
    filter by, and the action arguments an argument scope fills in.

    `tenant_filter` lists the tenants a tenant-less read is limited to, or is
    `nil` when the read is not limited by tenant.
    """

    @enforce_keys [:resource, :action]
    defstruct [:resource, :action, :tenant, :tenant_filter, text: "", scopes: %{}, arguments: %{}]

    @type t :: %__MODULE__{
            resource: module(),
            action: Ash.Resource.Actions.Read.t(),
            tenant: term(),
            tenant_filter: [term()] | nil,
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
    `:max_concurrency` at a time, each within `:timeout` milliseconds. A resource
    whose read raises, fails, or times out is left out rather than failing the
    search.

    `:present` sets presentation per resource from the provider, overriding the
    resource's own `searchable` values: `present: [{MyApp.Ticket, icon: "ticket",
    href: {MyAppWeb.Paths, :ticket, []}}]`. It accepts `:group`, `:order`, `:icon`,
    `:label`, `:sublabel`, and `:href`.

    A module that `use`s this one can override any of `resources/1`, `plan/2`,
    `run/2`, `rank/3`, and `to_result/3`, and call `super` for the default.

    ## Tenancy

    A `scope` whose path is a resource's multitenancy attribute is its tenant
    scope. Typed scope values are kept only when the actor can read them from the
    scope's `:resource`, at most `:scope_value_limit` per scope (default 10).
    When the palette passes `:tenant`, the search stays inside that tenant, and a
    typed value for another tenant matches nothing. With tenant values, a
    tenant-enforcing action reads once per tenant, and a tenant-less action reads
    once, limited to those tenants. Without them, a tenant-enforcing action is
    skipped and a tenant-less one reads once. Every read is filtered by every
    active path scope. An argument scope instead passes each value to the search
    action in its own read, and a resource whose required argument has no value
    is left out.

    A result's value is `"<kind>:<primary key>"`, or `"<kind>:<tenant>:<primary
    key>"` for a resource with attribute multitenancy. `fetch/2` reads it back
    through the resource's primary read action, as that tenant.
    """

    @behaviour Flicker.Provider

    alias Flicker.{Facet, Query, Result}
    alias Flicker.Searchable.{Group, Info, Job, Scope}

    require Ash.Expr
    require Ash.Query
    require Logger

    @default_group_limit 5
    @default_scope_value_limit 10
    @default_timeout 5_000
    @presentation [:group, :order, :icon, :label, :sublabel, :href]
    @options [
      :otp_app,
      :domains,
      :resources,
      :scopes,
      :present,
      :group_limit,
      :scope_value_limit,
      :max_concurrency,
      :timeout
    ]
    @scope_options [:label, :resource, :search, :option_label, :read_action]

    @doc "The searchable resources taking part. Defaults to `resources/1`."
    @callback resources(opts :: keyword()) :: [module()]

    @doc "The reads to run for a query. Defaults to `plan/2`."
    @callback plan(Query.t(), opts :: keyword()) :: [Job.t()]

    @doc "Runs the planned reads, one group per resource. Defaults to `run/2`."
    @callback run([Job.t()], opts :: keyword()) :: [Group.t()]

    @doc "Orders the groups and the records within them. Defaults to `rank/3`."
    @callback rank([Group.t()], Query.t(), opts :: keyword()) :: [Group.t()]

    @doc "Turns one record into a result. Defaults to `to_result/3`."
    @callback to_result(record :: struct(), Group.t(), context :: map()) :: Result.t()

    @doc false
    defmacro __using__(config) do
      quote do
        @behaviour Flicker.Provider
        @behaviour Flicker.Searchable.Provider

        @flicker_searchable_config Flicker.Searchable.Provider.validate_config!(unquote(config))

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
        defdelegate rank(groups, query, opts), to: Flicker.Searchable.Provider

        @impl Flicker.Searchable.Provider
        defdelegate to_result(record, group, context), to: Flicker.Searchable.Provider

        defoverridable resources: 1, plan: 2, run: 2, rank: 3, to_result: 3
      end
    end

    # Runs in the using module's body, so options built by a function call are
    # checked with their values.
    @doc false
    @spec validate_config!(keyword()) :: keyword()
    def validate_config!(config) do
      if !Keyword.keyword?(config),
        do:
          raise(
            ArgumentError,
            "Flicker.Searchable.Provider expects a keyword list, got: #{inspect(config)}"
          )

      reject_unknown!(Keyword.keys(config), @options, "option")

      for {key, scope} <- Keyword.get(config, :scopes, []) do
        if !Keyword.keyword?(scope),
          do:
            raise(
              ArgumentError,
              "Flicker.Searchable.Provider scope #{inspect(key)} expects a keyword list"
            )

        reject_unknown!(Keyword.keys(scope), @scope_options, "option in scope #{inspect(key)}")
      end

      for entry <- Keyword.get(config, :present, []) do
        case entry do
          {resource, overrides} when is_atom(resource) and is_list(overrides) ->
            if !Keyword.keyword?(overrides),
              do:
                raise(
                  ArgumentError,
                  "Flicker.Searchable.Provider :present expects {resource, keyword} pairs"
                )

            reject_unknown!(
              Keyword.keys(overrides),
              @presentation,
              "key in :present for #{inspect(resource)}"
            )

          other ->
            raise ArgumentError,
                  "Flicker.Searchable.Provider :present expects {resource, keyword} pairs, got: #{inspect(other)}"
        end
      end

      config
    end

    defp reject_unknown!(keys, known, what) do
      case keys -- known do
        [] ->
          :ok

        unknown ->
          raise ArgumentError,
                "Flicker.Searchable.Provider got unknown #{what}: #{inspect(unknown)}. Known: #{inspect(known)}"
      end
    end

    @impl Flicker.Provider
    @doc "Searches every searchable resource for `query`, grouped and ranked. See the moduledoc."
    @spec search(Query.t(), keyword()) :: {:ok, [Result.t()]} | {:error, term()}
    def search(query, opts), do: search_with(__MODULE__, query, opts)

    @impl Flicker.Provider
    @doc "Resolves result values back to results, one read per resource and tenant."
    @spec fetch([term()], keyword()) :: {:ok, [Result.t()]} | {:error, term()}
    def fetch(values, opts), do: fetch_with(__MODULE__, values, opts)

    @doc "Runs `search/2` through `module`'s callbacks, so a host's overrides apply."
    @spec search_with(module(), Query.t(), keyword()) :: {:ok, [Result.t()]}
    def search_with(module, %Query{} = query, opts) do
      opts = Keyword.put(opts, :resources, unique_kinds!(module.resources(opts)))

      results =
        query
        |> module.plan(opts)
        |> module.run(opts)
        |> module.rank(query, opts)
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
      by_kind = opts |> module.resources() |> unique_kinds!() |> Map.new(&{Info.kind(&1), &1})

      results =
        values
        |> Enum.map(&String.split(to_string(&1), ":", parts: 2))
        |> Enum.filter(&match?([_kind, _rest], &1))
        |> Enum.group_by(&List.first/1, &List.last/1)
        |> Enum.flat_map(fn {kind, rests} ->
          case Map.fetch(by_kind, kind) do
            {:ok, resource} -> fetch_resource(module, resource, rests, opts)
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

    defp unique_kinds!(resources) do
      resources
      |> Enum.group_by(&Info.kind/1)
      |> Enum.find(fn {_kind, group} -> length(group) > 1 end)
      |> case do
        nil ->
          resources

        {kind, group} ->
          raise ArgumentError,
                "Flicker.Searchable resources #{inspect(group)} share the kind #{inspect(kind)}. " <>
                  "Set a distinct `kind` in each one's searchable block."
      end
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

        for {tenant, tenant_filter} <- tenant_reads(resource, action, scopes, opts),
            arguments <- argument_sets(resource, action, scopes) do
          %{job | tenant: tenant, tenant_filter: tenant_filter, arguments: arguments}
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
      |> Task.async_stream(&isolated_read(&1, opts),
        max_concurrency: Keyword.get(opts, :max_concurrency, System.schedulers_online()),
        timeout: Keyword.get(opts, :timeout, @default_timeout),
        on_timeout: :kill_task,
        zip_input_on_exit: true
      )
      |> Enum.flat_map(fn
        {:ok, {:ok, read}} -> [read]
        {:ok, {:error, job, error}} -> log_failure(job.resource, error)
        {:exit, {job, reason}} -> log_failure(job.resource, {:exit, reason})
      end)
      |> Enum.group_by(&elem(&1, 0))
      |> Enum.map(fn {resource, reads} -> group(resource, reads, opts) end)
    end

    @doc "Orders groups with an exact reference first, then by `order`, then by heading."
    @spec rank([Group.t()], Query.t(), keyword()) :: [Group.t()]
    def rank(groups, _query, _opts), do: Enum.sort_by(groups, &{&1.exact == [], &1.order, &1.label})

    @doc """
    The `Flicker.Result` for `record` in `group`, with presentation from
    `:present` in `context.opts` or else the resource's `searchable` block.
    """
    @spec to_result(struct(), Group.t(), map()) :: Result.t()
    def to_result(record, %Group{resource: resource, label: group_label}, context) do
      opts = Map.get(context, :opts, [])

      %Result{
        value: value(resource, record),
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
      configs = Keyword.get(opts, :scopes, [])
      limit = Keyword.get(opts, :scope_value_limit, @default_scope_value_limit)

      facets
      |> Enum.filter(fn {key, _op, _value} -> Keyword.has_key?(configs, key) end)
      |> Enum.group_by(fn {key, _op, _value} -> key end, fn {_key, _op, value} -> value end)
      |> Map.new(fn {key, values} ->
        values = values |> Enum.uniq() |> Enum.take(limit)
        {key, readable_values(Keyword.fetch!(configs, key), values, opts)}
      end)
    end

    # A typed value counts only when the actor can read it, so `org:<id>` cannot
    # reach a tenant the actor could not pick from the facet's suggestions.
    defp readable_values(config, values, opts) do
      resource = Keyword.fetch!(config, :resource)
      [primary_key] = Ash.Resource.Info.primary_key(resource)
      action = config[:read_action] || Ash.Resource.Info.primary_action!(resource, :read).name

      resource
      |> Ash.Query.for_read(action, %{}, actor: opts[:actor], tenant: opts[:tenant])
      |> Ash.Query.filter(^Ash.Expr.ref(primary_key) in ^values)
      |> Ash.read(actor: opts[:actor], tenant: opts[:tenant])
      |> case do
        {:ok, records} -> records |> Enum.map(&Map.fetch!(&1, primary_key)) |> Enum.uniq()
        {:error, error} -> log_failure(resource, error)
      end
    end

    defp search_action(resource) do
      name = Info.option(resource, :search_action) || Info.option(resource, :read_action)

      if name,
        do: Ash.Resource.Info.action(resource, name),
        else: Ash.Resource.Info.primary_action!(resource, :read)
    end

    # `{tenant, tenant_filter}` per read.
    defp tenant_reads(resource, action, scopes, opts) do
      case Ash.Resource.Info.multitenancy_strategy(resource) do
        :attribute -> attribute_tenant_reads(resource, action, scopes, opts)
        :context -> context_tenant_reads(resource, action, opts)
        nil -> [{nil, nil}]
      end
    end

    defp context_tenant_reads(resource, action, opts) do
      if enforces_tenant?(resource, action) and is_nil(opts[:tenant]),
        do: [],
        else: [{opts[:tenant], nil}]
    end

    defp attribute_tenant_reads(resource, action, scopes, opts) do
      pinned = opts[:tenant] && to_string(Ash.ToTenant.to_tenant(opts[:tenant], resource))

      tenants =
        case {tenant_scope_values(resource, scopes), pinned} do
          {nil, nil} -> nil
          {nil, pinned} -> [pinned]
          {values, nil} -> values
          {values, pinned} -> Enum.filter(values, &(to_string(&1) == pinned))
        end

      enforces? = enforces_tenant?(resource, action)

      cond do
        tenants == [] -> []
        is_nil(tenants) and enforces? -> []
        is_nil(tenants) -> [{nil, nil}]
        enforces? and pinned -> [{opts[:tenant], nil}]
        enforces? -> Enum.map(tenants, &{&1, nil})
        true -> [{nil, tenants}]
      end
    end

    defp tenant_scope_values(resource, scopes) do
      attribute = Ash.Resource.Info.multitenancy_attribute(resource)

      Enum.find_value(scopes, fn {key, values} ->
        if match?(%Scope{path: [^attribute]}, Info.scope(resource, key)), do: values
      end)
    end

    defp enforces_tenant?(resource, action) do
      not Ash.Resource.Info.multitenancy_global?(resource) and
        action.multitenancy in [nil, :enforce]
    end

    defp isolated_read(job, opts) do
      {:ok, read_job(job, opts)}
    rescue
      error -> {:error, job, error}
    catch
      kind, reason -> {:error, job, {kind, reason}}
    end

    defp read_job(%Job{resource: resource} = job, opts) do
      exact = if job.text == "", do: [], else: exact(job, opts)

      matches =
        job
        |> base_query(job.text, opts)
        |> text_filter(job, opts)
        |> apply_sort(Info.option(resource, :sort))
        |> Ash.Query.limit(group_limit(resource, opts))
        |> read!(job, opts)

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
            |> read!(job, opts)
        end
      end)
    end

    # A search action matches the text itself, so it gets the text as its query
    # argument; `nil` asks it for no text filter, as an exact-reference read needs.
    defp base_query(%Job{resource: resource, action: action} = job, text, opts) do
      args =
        if Info.option(resource, :search_action),
          do:
            Map.put(
              job.arguments,
              Info.option(resource, :query_argument, :query),
              blank_to_nil(text)
            ),
          else: job.arguments

      resource
      |> Ash.Query.for_read(action.name, args, actor: opts[:actor], tenant: job.tenant)
      |> Ash.Query.load(Info.option(resource, :load))
      |> tenant_filter(job)
      |> scope_filter(job)
    end

    defp blank_to_nil(text) when text in [nil, ""], do: nil
    defp blank_to_nil(text), do: text

    defp tenant_filter(query, %Job{tenant_filter: nil}), do: query

    defp tenant_filter(query, %Job{resource: resource, tenant_filter: tenants}) do
      attribute = Ash.Resource.Info.multitenancy_attribute(resource)
      Ash.Query.filter(query, ^Ash.Expr.ref(attribute) in ^tenants)
    end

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

    defp read!(query, %Job{tenant: tenant}, opts) do
      case Ash.read(query, actor: opts[:actor], tenant: tenant) do
        {:ok, records} -> records
        {:error, error} -> raise Ash.Error.to_error_class(error)
      end
    end

    # Invalid input, such as a malformed `org:` value, is expected on every
    # keystroke, so it logs at debug; anything else is a real failure.
    defp log_failure(resource, error) do
      level = if expected_failure?(error), do: :debug, else: :warning

      Logger.log(level, fn ->
        "Flicker.Searchable left out #{inspect(resource)}: #{describe(error)}"
      end)

      []
    end

    defp expected_failure?(%Ash.Error.Invalid{}), do: true
    defp expected_failure?(%Ash.Error.Forbidden{}), do: true
    defp expected_failure?(_error), do: false

    defp describe({:exit, :timeout}), do: "timed out"
    defp describe({:exit, reason}), do: "exited with #{inspect(reason)}"
    defp describe({kind, reason}) when kind in [:throw, :exit], do: "#{kind} #{inspect(reason)}"
    defp describe(error) when is_exception(error), do: Exception.message(error)
    defp describe(error), do: inspect(error)

    defp group_limit(resource, opts),
      do: Info.option(resource, :limit) || Keyword.get(opts, :group_limit, @default_group_limit)

    defp group(resource, reads, opts) do
      exact = reads |> Enum.flat_map(&elem(&1, 1)) |> Enum.uniq()

      matches =
        reads
        |> Enum.map(&elem(&1, 2))
        |> merge(resource)
        |> Enum.uniq()
        |> Enum.reject(&(&1 in exact))

      %Group{
        resource: resource,
        label: present(resource, :group, opts) || Info.group(resource),
        order: present(resource, :order, opts),
        exact: exact,
        matches: Enum.take(matches, max(group_limit(resource, opts) - length(exact), 0))
      }
    end

    # Several reads of one resource (one per tenant or argument value) merge by
    # the resource's sort, or alternate so no single read fills the group.
    defp merge([rows], _resource), do: rows

    defp merge(row_lists, resource) do
      case Info.option(resource, :sort) do
        nil ->
          interleave(row_lists)

        sort ->
          row_lists
          |> Enum.concat()
          |> Ash.Sort.runtime_sort(sort, domain: Ash.Resource.Info.domain(resource))
      end
    end

    defp interleave(row_lists) do
      case Enum.reject(row_lists, &(&1 == [])) do
        [] -> []
        row_lists -> Enum.map(row_lists, &hd/1) ++ interleave(Enum.map(row_lists, &tl/1))
      end
    end

    defp fetch_resource(module, resource, rests, opts) do
      group = group(resource, [], opts)

      rests
      |> Enum.map(&split_tenant(resource, &1, opts))
      |> Enum.reject(&is_nil/1)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.flat_map(fn {tenant, ids} -> fetch_records(resource, tenant, ids, opts) end)
      |> Enum.map(&module.to_result(&1, group, %{exact?: false, opts: opts}))
    end

    # A pinned tenant refuses values from any other tenant.
    defp split_tenant(resource, rest, opts) do
      pinned = opts[:tenant] && to_string(Ash.ToTenant.to_tenant(opts[:tenant], resource))

      case {Ash.Resource.Info.multitenancy_strategy(resource), String.split(rest, ":", parts: 2)} do
        {:attribute, [tenant, id]} when is_nil(pinned) or tenant == pinned -> {tenant, id}
        {:attribute, _other} -> nil
        {_strategy, _parts} -> {opts[:tenant], rest}
      end
    end

    defp fetch_records(resource, tenant, ids, opts) do
      [primary_key] = Ash.Resource.Info.primary_key(resource)
      action = Ash.Resource.Info.primary_action!(resource, :read)

      resource
      |> Ash.Query.for_read(action.name, %{}, actor: opts[:actor], tenant: tenant)
      |> Ash.Query.load(Info.option(resource, :load))
      |> Ash.Query.filter(^Ash.Expr.ref(primary_key) in ^ids)
      |> Ash.read(actor: opts[:actor], tenant: tenant)
      |> case do
        {:ok, records} -> records
        {:error, error} -> log_failure(resource, error)
      end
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

    defp value(resource, record) do
      [primary_key] = Ash.Resource.Info.primary_key(resource)

      case Ash.Resource.Info.multitenancy_strategy(resource) do
        :attribute ->
          tenant = Map.fetch!(record, Ash.Resource.Info.multitenancy_attribute(resource))
          "#{Info.kind(resource)}:#{tenant}:#{Map.fetch!(record, primary_key)}"

        _other ->
          "#{Info.kind(resource)}:#{Map.fetch!(record, primary_key)}"
      end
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
