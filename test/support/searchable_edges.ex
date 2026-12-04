if Code.ensure_loaded?(Ash) do
  defmodule Flicker.Test.SearchEdges do
    @moduledoc """
    Fixtures for `Flicker.Searchable.Provider` edge cases: a tenant-less resource
    with no membership policy, a resource whose match raises, and one whose match
    outlasts the provider's timeout.
    """

    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource(Flicker.Test.SearchEdges.Memo)
      resource(Flicker.Test.SearchEdges.Boom)
      resource(Flicker.Test.SearchEdges.Slow)
    end

    @doc "Creates a memo in `org`."
    @spec memo!(struct(), String.t()) :: struct()
    def memo!(org, title),
      do: Ash.create!(Flicker.Test.SearchEdges.Memo, %{title: title}, tenant: org.id, authorize?: false)
  end

  defmodule Flicker.Test.SearchEdges.Memo do
    @moduledoc "A memo, searchable across organisations, with no policy of its own."

    use Ash.Resource,
      domain: Flicker.Test.SearchEdges,
      data_layer: Ash.DataLayer.Ets,
      extensions: [Flicker.Searchable]

    ets do
      private?(false)
    end

    multitenancy do
      strategy(:attribute)
      attribute(:org_id)
    end

    attributes do
      uuid_primary_key(:id)
      attribute(:title, :string, public?: true, allow_nil?: false)
      attribute(:org_id, :uuid, public?: true, allow_nil?: false)
    end

    actions do
      defaults([:read, create: [:title]])

      read :search do
        multitenancy(:bypass_all)
        argument(:text, :string, allow_nil?: true)
        filter(expr(is_nil(^arg(:text)) or contains(title, ^arg(:text))))
      end
    end

    searchable do
      search_action(:search)
      query_argument(:text)
      label(:title)
      scope(:org, :org_id)
    end
  end

  defmodule Flicker.Test.SearchEdges.Raise do
    @moduledoc "A match that raises."

    @behaviour Flicker.Searchable.Search

    @impl true
    def query(_query, _text, _context), do: raise("boom")
  end

  defmodule Flicker.Test.SearchEdges.Sleep do
    @moduledoc "A match that sleeps past any short timeout."

    @behaviour Flicker.Searchable.Search

    @impl true
    def query(query, _text, _context) do
      Process.sleep(500)
      query
    end
  end

  defmodule Flicker.Test.SearchEdges.Boom do
    @moduledoc "A resource whose match raises."

    use Ash.Resource,
      domain: Flicker.Test.SearchEdges,
      data_layer: Ash.DataLayer.Ets,
      extensions: [Flicker.Searchable]

    attributes do
      uuid_primary_key(:id)
      attribute(:title, :string, public?: true)
    end

    actions do
      defaults([:read])
    end

    searchable do
      search(Flicker.Test.SearchEdges.Raise)
      label(:title)
    end
  end

  defmodule Flicker.Test.SearchEdges.Slow do
    @moduledoc "A resource whose match outlasts a short timeout."

    use Ash.Resource,
      domain: Flicker.Test.SearchEdges,
      data_layer: Ash.DataLayer.Ets,
      extensions: [Flicker.Searchable]

    attributes do
      uuid_primary_key(:id)
      attribute(:title, :string, public?: true)
    end

    actions do
      defaults([:read])
    end

    searchable do
      search(Flicker.Test.SearchEdges.Sleep)
      label(:title)
    end
  end

  defmodule Flicker.Test.SearchEdges.Search do
    @moduledoc "The edge-case fixture's global search."

    use Flicker.Searchable.Provider,
      domains: [Flicker.Test.SearchEdges],
      scopes: [
        org: [
          label: "Org",
          resource: Flicker.Test.Tenancy.Org,
          search: [:name],
          option_label: :name
        ]
      ]
  end

  defmodule Flicker.Test.SearchKinds do
    @moduledoc "Two resources whose short names collide, and one that sets its own kind."

    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource(Flicker.Test.SearchKinds.Billing.Account)
      resource(Flicker.Test.SearchKinds.Auth.Account)
      resource(Flicker.Test.SearchKinds.Admin.Account)
    end
  end

  defmodule Flicker.Test.SearchKinds.Billing.Account do
    @moduledoc "An account."

    use Ash.Resource,
      domain: Flicker.Test.SearchKinds,
      data_layer: Ash.DataLayer.Ets,
      extensions: [Flicker.Searchable]

    ets do
      private?(false)
    end

    attributes do
      uuid_primary_key(:id)
      attribute(:name, :string, public?: true)
    end

    actions do
      defaults([:read, create: [:name]])
    end

    searchable do
      match([:name])
      label(:name)
    end
  end

  defmodule Flicker.Test.SearchKinds.Auth.Account do
    @moduledoc "An account."

    use Ash.Resource,
      domain: Flicker.Test.SearchKinds,
      data_layer: Ash.DataLayer.Ets,
      extensions: [Flicker.Searchable]

    ets do
      private?(false)
    end

    attributes do
      uuid_primary_key(:id)
      attribute(:name, :string, public?: true)
    end

    actions do
      defaults([:read, create: [:name]])
    end

    searchable do
      match([:name])
      label(:name)
    end
  end

  defmodule Flicker.Test.SearchKinds.Admin.Account do
    @moduledoc "An account."

    use Ash.Resource,
      domain: Flicker.Test.SearchKinds,
      data_layer: Ash.DataLayer.Ets,
      extensions: [Flicker.Searchable]

    ets do
      private?(false)
    end

    attributes do
      uuid_primary_key(:id)
      attribute(:name, :string, public?: true)
    end

    actions do
      defaults([:read, create: [:name]])
    end

    searchable do
      match([:name])
      label(:name)
      kind("admin_account")
    end
  end
end
