if Code.ensure_loaded?(Ash) and Code.ensure_loaded?(Spark.Dsl.Extension) do
  defmodule Flicker.Searchable.Verifiers.Tenancy do
    @moduledoc """
    Checks a searchable resource's tenancy at compile time.

    It rejects a block that sets both `search_action` and `search`. For a resource
    with attribute multitenancy and no `scope` on its multitenancy attribute, it
    warns: a tenant-enforcing search action can then run only when the palette
    passes `tenant`, and a tenant-less one cannot be narrowed by an `org:` facet.
    """

    use Spark.Dsl.Verifier

    alias Spark.Dsl.Verifier

    @impl true
    def verify(dsl) do
      resource = Verifier.get_persisted(dsl, :module)

      if Verifier.get_option(dsl, [:searchable], :search_action) &&
           Verifier.get_option(dsl, [:searchable], :search) do
        {:error,
         Spark.Error.DslError.exception(
           module: resource,
           path: [:searchable],
           message: "set either search_action or search, not both"
         )}
      else
        verify_tenancy(dsl, resource)
      end
    end

    defp verify_tenancy(dsl, resource) do
      strategy = Verifier.get_option(dsl, [:multitenancy], :strategy)
      attribute = Verifier.get_option(dsl, [:multitenancy], :attribute)
      global? = Verifier.get_option(dsl, [:multitenancy], :global?)

      if strategy == :attribute and not tenant_scope?(dsl, attribute) do
        {:warn, warning(resource, attribute, enforces_tenant?(dsl) and not global?)}
      else
        :ok
      end
    end

    defp tenant_scope?(dsl, attribute) do
      dsl
      |> Verifier.get_entities([:searchable])
      |> Enum.any?(&match?(%Flicker.Searchable.Scope{path: [^attribute]}, &1))
    end

    defp enforces_tenant?(dsl) do
      name =
        Verifier.get_option(dsl, [:searchable], :search_action) ||
          Verifier.get_option(dsl, [:searchable], :read_action)

      action =
        if name,
          do: Ash.Resource.Info.action(dsl, name),
          else: Ash.Resource.Info.primary_action(dsl, :read)

      action && action.multitenancy in [nil, :enforce]
    end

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
