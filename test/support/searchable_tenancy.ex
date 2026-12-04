if Code.ensure_loaded?(Ash) do
  defmodule Flicker.Test.Tenancy do
    @moduledoc """
    A multitenant fixture for `Flicker.Searchable.Provider`: organisations as
    tenants, notes searchable across them through a tenant-less search action,
    tasks that can only be read as one organisation, and cases read through an
    action that takes the app as an argument.
    """

    use Ash.Domain, validate_config_inclusion?: false

    resources do
      resource(Flicker.Test.Tenancy.Org)
      resource(Flicker.Test.Tenancy.Note)
      resource(Flicker.Test.Tenancy.Task)
      resource(Flicker.Test.Tenancy.App)
      resource(Flicker.Test.Tenancy.Case)
    end

    @doc "Creates an organisation."
    @spec org!(String.t()) :: struct()
    def org!(name), do: Ash.create!(Flicker.Test.Tenancy.Org, %{name: name}, authorize?: false)

    @doc "Creates a note in `org`."
    @spec note!(struct(), String.t(), integer()) :: struct()
    def note!(org, title, number \\ 1),
      do: Ash.create!(Flicker.Test.Tenancy.Note, %{title: title, number: number}, tenant: org.id, authorize?: false)

    @doc "Creates a task in `org`."
    @spec task!(struct(), String.t()) :: struct()
    def task!(org, code), do: Ash.create!(Flicker.Test.Tenancy.Task, %{code: code}, tenant: org.id, authorize?: false)

    @doc "Creates an app in `org`."
    @spec app!(struct(), String.t()) :: struct()
    def app!(org, name), do: Ash.create!(Flicker.Test.Tenancy.App, %{name: name, org_id: org.id}, authorize?: false)

    @doc "Creates a case in `app`."
    @spec case!(struct(), String.t()) :: struct()
    def case!(app, title),
      do: Ash.create!(Flicker.Test.Tenancy.Case, %{title: title, app_id: app.id}, tenant: app.org_id, authorize?: false)
  end

  defmodule Flicker.Test.Tenancy.Org do
    @moduledoc "An organisation, the tenant."

    use Ash.Resource, domain: Flicker.Test.Tenancy, data_layer: Ash.DataLayer.Ets

    ets do
      private?(false)
    end

    attributes do
      uuid_primary_key(:id)
      attribute(:name, :string, public?: true, allow_nil?: false)
    end

    actions do
      defaults([:read, create: [:name]])
    end
  end

  defmodule Flicker.Test.Tenancy.Note do
    @moduledoc "A note, searchable across organisations through its `:search` action."

    use Ash.Resource,
      domain: Flicker.Test.Tenancy,
      data_layer: Ash.DataLayer.Ets,
      authorizers: [Ash.Policy.Authorizer],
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
      attribute(:number, :integer, public?: true, allow_nil?: false)
      attribute(:org_id, :uuid, public?: true, allow_nil?: false)
    end

    actions do
      defaults([:read, create: [:title, :number]])

      read :search do
        multitenancy(:bypass_all)
        argument(:query, :string, allow_nil?: true)
        filter(expr(is_nil(^arg(:query)) or contains(title, ^arg(:query))))
      end
    end

    searchable do
      group("Notes")
      search_action(:search)
      label(:title)
      href({Flicker.Test.Tenancy.Paths, :note, ["/notes"]})

      reference(fn text ->
        case Regex.run(~r/\AN-(\d+)\z/, text) do
          [_all, number] -> [number: String.to_integer(number)]
          nil -> nil
        end
      end)

      scope(:org, :org_id)
    end

    policies do
      policy action_type(:read) do
        authorize_if(expr(org_id in ^actor(:org_ids)))
      end
    end
  end

  defmodule Flicker.Test.Tenancy.Task do
    @moduledoc "A task, readable only as one organisation, matched by a `Flicker.Searchable.Search` module."

    use Ash.Resource,
      domain: Flicker.Test.Tenancy,
      data_layer: Ash.DataLayer.Ets,
      authorizers: [Ash.Policy.Authorizer],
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
      attribute(:code, :string, public?: true, allow_nil?: false)
      attribute(:org_id, :uuid, public?: true, allow_nil?: false)
    end

    actions do
      defaults([:read, create: [:code]])
    end

    searchable do
      group("Tasks")
      search(Flicker.Test.Tenancy.CodePrefix)
      label(:code)
      scope(:org, :org_id)
    end

    policies do
      policy action_type(:read) do
        authorize_if(expr(org_id in ^actor(:org_ids)))
      end
    end
  end

  defmodule Flicker.Test.Tenancy.App do
    @moduledoc "An app within an organisation."

    use Ash.Resource, domain: Flicker.Test.Tenancy, data_layer: Ash.DataLayer.Ets

    ets do
      private?(false)
    end

    attributes do
      uuid_primary_key(:id)
      attribute(:name, :string, public?: true, allow_nil?: false)
      attribute(:org_id, :uuid, public?: true, allow_nil?: false)
    end

    actions do
      defaults([:read, create: [:name, :org_id]])
    end
  end

  defmodule Flicker.Test.Tenancy.Case do
    @moduledoc "A case, read through `:current`, which takes the app as an argument."

    use Ash.Resource,
      domain: Flicker.Test.Tenancy,
      data_layer: Ash.DataLayer.Ets,
      authorizers: [Ash.Policy.Authorizer],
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
      attribute(:app_id, :uuid, public?: true, allow_nil?: false)
      attribute(:org_id, :uuid, public?: true, allow_nil?: false)
    end

    actions do
      defaults([:read, create: [:title, :app_id]])

      read :current do
        multitenancy(:bypass_all)
        argument(:app_id, :uuid, allow_nil?: false)
        filter(expr(app_id == ^arg(:app_id)))
      end
    end

    searchable do
      group("Cases")
      read_action(:current)
      match([:title])
      label(:title)
      scope(:org, :org_id)
      scope(:app, argument: :app_id)
    end

    policies do
      policy action_type(:read) do
        authorize_if(expr(org_id in ^actor(:org_ids)))
      end
    end
  end

  defmodule Flicker.Test.Tenancy.CodePrefix do
    @moduledoc "Matches a task whose code starts with the typed text."

    @behaviour Flicker.Searchable.Search

    require Ash.Query

    @impl true
    def query(query, text, _context), do: Ash.Query.filter(query, string_starts_with(code, ^text))
  end

  defmodule Flicker.Test.Tenancy.Paths do
    @moduledoc "Builds hrefs for the tenancy fixture."

    @doc "A note's path under `prefix`."
    @spec note(struct(), String.t()) :: String.t()
    def note(note, prefix), do: "#{prefix}/#{note.id}"
  end

  defmodule Flicker.Test.Tenancy.Search do
    @moduledoc "The fixture's global search, with an `org:` tenant scope."

    use Flicker.Searchable.Provider,
      domains: [Flicker.Test.Tenancy],
      scopes: [
        org: [
          label: "Org",
          resource: Flicker.Test.Tenancy.Org,
          search: [:name],
          option_label: :name
        ],
        app: [
          label: "App",
          resource: Flicker.Test.Tenancy.App,
          search: [:name],
          option_label: :name
        ]
      ]
  end
end
