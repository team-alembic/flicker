if Code.ensure_loaded?(Spark.Dsl.Extension) do
  defmodule Flicker.Searchable.Reference do
    @moduledoc """
    An exact-reference parser declared with `reference` in a `searchable` block.

    `parse` receives the trimmed search text and returns `nil` when the text is
    not a reference to this resource, or a filter (anything `Ash.Query.do_filter/2`
    accepts) that names the one record the reference points at.
    """

    defstruct [:parse, :__identifier__, :__spark_metadata__]

    @type t :: %__MODULE__{parse: (String.t() -> term() | nil)}
  end

  defmodule Flicker.Searchable.Scope do
    @moduledoc """
    A shared scope facet declared with `scope` in a `searchable` block.

    `key` names a facet the federated provider offers across every searchable
    resource, such as `:org`. Either `path`, the attribute or relationship path
    this resource filters on for that facet, or `argument`, an argument of the
    search action that receives each facet value in its own read.
    """

    defstruct [:key, :path, :argument, :__identifier__, :__spark_metadata__]

    @type t :: %__MODULE__{key: atom(), path: [atom()] | nil, argument: atom() | nil}
  end

  defmodule Flicker.Searchable.Search do
    @moduledoc """
    A resource's own text match, named with `search` in its `searchable` block.

    `query/3` receives the scoped, actor-bound `Ash.Query` and the trimmed text,
    and returns the query with the match applied. The context map carries
    `:resource`, `:actor`, and `:tenant`.
    """

    @callback query(Ash.Query.t(), String.t(), map()) :: Ash.Query.t()
  end

  defmodule Flicker.Searchable.Dsl do
    @moduledoc false

    @doc false
    def section do
      %Spark.Dsl.Section{
        name: :searchable,
        describe: "How this resource appears in a federated Flicker search.",
        entities: [reference(), scope()],
        schema: [
          group: [
            type: :string,
            doc: "The group heading. Defaults to the resource's short name, pluralised."
          ],
          kind: [
            type: :string,
            doc:
              "The prefix of this resource's result values, unique within a provider. " <>
                "Defaults to the resource's short name, underscored."
          ],
          order: [
            type: :integer,
            default: 100,
            doc: "Group order across resources; lower comes first."
          ],
          icon: [
            type: :string,
            doc: "An icon name, carried as `meta.icon` for the host's option slot."
          ],
          match: [
            type: {:list, :atom},
            default: [],
            doc: "Attributes or calculations the free text matches, case-insensitively, as a substring."
          ],
          label: [
            type: {:or, [:atom, {:fun, 1}]},
            required: true,
            doc: "A field, or `fn record -> String.t() end`."
          ],
          sublabel: [
            type: {:or, [:atom, {:fun, 1}]},
            doc: "A field, or `fn record -> String.t() | nil end`."
          ],
          href: [
            type: {:or, [{:fun, 1}, {:tuple, [:atom, :atom, {:list, :any}]}]},
            doc:
              "`fn record -> path end` or `{module, function, args}`, called with the record first. Set as `meta.href`."
          ],
          search_action: [
            type: :atom,
            doc:
              "A read action that does its own text matching, given the typed text as its `query_argument` " <>
                "(`nil` for no text). Replaces `match` and `read_action` for this resource."
          ],
          query_argument: [
            type: :atom,
            default: :query,
            doc: "The argument of `search_action` that receives the typed text."
          ],
          search: [
            type: {:behaviour, Flicker.Searchable.Search},
            doc: "A module whose `query/3` applies the text match, in place of `match`."
          ],
          read_action: [
            type: :atom,
            doc: "The read action to run. Defaults to the primary read action."
          ],
          load: [
            type: :any,
            default: [],
            doc: "Loads applied to every read, for labels and hrefs."
          ],
          sort: [type: :any, doc: "Sort applied within the group."],
          limit: [
            type: :pos_integer,
            doc: "Results in this group. Defaults to the provider's `:group_limit`."
          ]
        ]
      }
    end

    defp reference do
      %Spark.Dsl.Entity{
        name: :reference,
        describe: "Parses typed text as an exact reference to one record, which then ranks first.",
        target: Flicker.Searchable.Reference,
        args: [:parse],
        identifier: {:auto, :unique_integer},
        schema: [
          parse: [
            type: {:fun, 1},
            required: true,
            doc: "`fn text -> nil | filter end`. The filter is passed to `Ash.Query.do_filter/2`."
          ]
        ]
      }
    end

    defp scope do
      %Spark.Dsl.Entity{
        name: :scope,
        describe: "Maps a shared scope facet, such as `org:`, to this resource's own attribute or path.",
        target: Flicker.Searchable.Scope,
        args: [:key, {:optional, :path}],
        identifier: :key,
        schema: [
          key: [type: :atom, required: true, doc: "The shared facet key, such as `:org`."],
          path: [
            type: {:wrap_list, :atom},
            doc: "An attribute (`:organisation_id`) or a relationship path ending in one (`[:app, :organisation_id]`)."
          ],
          argument: [
            type: :atom,
            doc:
              "An argument of the search action that takes the facet value, such as `:app_id`. " <>
                "Each value gets its own read. Set this or `path`, not both."
          ]
        ]
      }
    end
  end

  defmodule Flicker.Searchable do
    @moduledoc """
    A Spark DSL extension that makes an Ash resource searchable from a
    federated `Flicker.Searchable.Provider` such as a ⌘K palette.

        use Ash.Resource, extensions: [Flicker.Searchable]

        searchable do
          group "Albums"
          match [:title]
          label :title
          sublabel fn album -> "\#{album.track_count} tracks" end
          href fn album -> "/records/album/\#{album.id}" end
          reference fn text -> ... end
          scope :genre, [:artist, :genre_id]
        end

    Reads always run as the palette's actor, so the resource's own policies decide
    what each user finds.
    """

    use Spark.Dsl.Extension,
      sections: [Flicker.Searchable.Dsl.section()],
      verifiers: [Flicker.Searchable.Verifiers.Config, Flicker.Searchable.Verifiers.Tenancy]
  end

  defmodule Flicker.Searchable.Info do
    @moduledoc "Reads a resource's `searchable` configuration."

    use Spark.InfoGenerator, extension: Flicker.Searchable, sections: [:searchable]

    @doc "Whether `resource` uses the `Flicker.Searchable` extension."
    @spec searchable?(module()) :: boolean()
    def searchable?(resource) do
      Code.ensure_loaded?(resource) and function_exported?(resource, :spark_dsl_config, 0) and
        Flicker.Searchable in Spark.extensions(resource)
    end

    @doc "A `searchable` option, or `default` when it is unset."
    @spec option(module(), atom(), term()) :: term()
    def option(resource, key, default \\ nil), do: Spark.Dsl.Extension.get_opt(resource, [:searchable], key, default)

    @doc "The group heading, defaulting to the resource's short name, pluralised."
    @spec group(module()) :: String.t()
    def group(resource), do: option(resource, :group) || resource |> short_name() |> pluralise()

    @doc "The prefix of the resource's result values, defaulting to its short name, underscored."
    @spec kind(module()) :: String.t()
    def kind(resource), do: option(resource, :kind) || resource |> short_name() |> Macro.underscore()

    defp short_name(resource), do: resource |> Module.split() |> List.last()

    @doc false
    @spec pluralise(String.t()) :: String.t()
    def pluralise(word) do
      cond do
        String.match?(word, ~r/[^aeiou]y\z/) -> String.slice(word, 0..-2//1) <> "ies"
        String.match?(word, ~r/(s|x|z|ch|sh)\z/) -> word <> "es"
        true -> word <> "s"
      end
    end

    @doc "The `scope` entity for `key`, or `nil` when this resource does not declare one."
    @spec scope(module(), atom()) :: Flicker.Searchable.Scope.t() | nil
    def scope(resource, key),
      do: resource |> searchable() |> Enum.find(&match?(%Flicker.Searchable.Scope{key: ^key}, &1))

    @doc "Every `reference` parser the resource declares."
    @spec references(module()) :: [Flicker.Searchable.Reference.t()]
    def references(resource), do: resource |> searchable() |> Enum.filter(&match?(%Flicker.Searchable.Reference{}, &1))
  end
end
