if Code.ensure_loaded?(Ash) and Code.ensure_loaded?(Spark.Dsl.Extension) do
  defmodule Flicker.Searchable.Verifiers.Tenancy do
    @moduledoc """
    Checks a searchable resource's match, scopes, and tenancy at compile time.

    It rejects a block that sets both `search_action` and `search`, a `scope` with
    neither or both of `path` and `argument`, and an argument scope naming an
    argument the search action does not take. For a resource with attribute
    multitenancy and no `scope` on its multitenancy attribute, it warns: a
    tenant-enforcing search action can then run only when the palette passes
    `tenant`, and a tenant-less one cannot be narrowed by an `org:` facet.
    """

    use Spark.Dsl.Verifier

    alias Flicker.Searchable.Scope
    alias Spark.Dsl.Verifier

    @impl true
    def verify(dsl) do
      resource = Verifier.get_persisted(dsl, :module)

      with :ok <- verify_match(dsl, resource),
           :ok <- verify_scopes(dsl, resource) do
        verify_tenancy(dsl, resource)
      end
    end

    defp verify_match(dsl, resource) do
      if Verifier.get_option(dsl, [:searchable], :search_action) &&
           Verifier.get_option(dsl, [:searchable], :search),
         do: error(resource, "set either search_action or search, not both"),
         else: :ok
    end

    defp verify_scopes(dsl, resource) do
      arguments =
        case search_action(dsl) do
          nil -> []
          action -> Enum.map(action.arguments, & &1.name)
        end

      dsl
      |> scopes()
      |> Enum.find_value(:ok, &scope_error(&1, arguments, resource))
    end

    defp scope_error(%Scope{key: key, path: nil, argument: nil}, _arguments, resource),
      do: error(resource, "scope #{inspect(key)} needs a path or an argument")

    defp scope_error(%Scope{key: key, path: path, argument: argument}, _arguments, resource)
         when not is_nil(path) and not is_nil(argument),
         do: error(resource, "scope #{inspect(key)} sets both a path and an argument")

    defp scope_error(%Scope{key: key, argument: argument}, arguments, resource) when not is_nil(argument) do
      if argument not in arguments,
        do:
          error(
            resource,
            "scope #{inspect(key)} names #{inspect(argument)}, which the search action does not take"
          )
    end

    defp scope_error(_path_scope, _arguments, _resource), do: nil

    defp verify_tenancy(dsl, resource) do
      strategy = Verifier.get_option(dsl, [:multitenancy], :strategy)
      attribute = Verifier.get_option(dsl, [:multitenancy], :attribute)
      global? = Verifier.get_option(dsl, [:multitenancy], :global?)

      if strategy == :attribute and
           not Enum.any?(scopes(dsl), &match?(%Scope{path: [^attribute]}, &1)) do
        {:warn, warning(resource, attribute, enforces_tenant?(dsl) and not global?)}
      else
        :ok
      end
    end

    defp scopes(dsl), do: dsl |> Verifier.get_entities([:searchable]) |> Enum.filter(&match?(%Scope{}, &1))

    defp enforces_tenant?(dsl) do
      action = search_action(dsl)
      action && action.multitenancy in [nil, :enforce]
    end

    defp search_action(dsl) do
      name =
        Verifier.get_option(dsl, [:searchable], :search_action) ||
          Verifier.get_option(dsl, [:searchable], :read_action)

      if name,
        do: Ash.Resource.Info.action(dsl, name),
        else: Ash.Resource.Info.primary_action(dsl, :read)
    end

    defp error(resource, message),
      do: {:error, Spark.Error.DslError.exception(module: resource, path: [:searchable], message: message)}

    defp warning(resource, attribute, true) do
      "#{inspect(resource)} is searchable, but its search action requires a tenant and no scope maps to " <>
        "#{inspect(attribute)}. A global search skips it unless the palette passes `tenant`. Add " <>
        "`scope :org, #{inspect(attribute)}`, or a search action with `multitenancy :bypass_all`."
    end

    defp warning(resource, attribute, false) do
      "#{inspect(resource)} is searchable across tenants, but no scope maps to #{inspect(attribute)}, " <>
        "so an `org:` facet leaves it out instead of narrowing it. Add `scope :org, #{inspect(attribute)}`."
    end
  end
end
