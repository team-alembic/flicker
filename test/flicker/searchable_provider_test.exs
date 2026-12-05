if Code.ensure_loaded?(Ash) do
  defmodule Flicker.SearchableProviderTest.Overridden do
    @moduledoc false

    use Flicker.Searchable.Provider,
      domains: [Dev.Music],
      present: [{Dev.Music.Album, group: "Records", icon: "album", href: {__MODULE__, :href, ["/x"]}}]

    @impl Flicker.Searchable.Provider
    def rank(groups, query, opts), do: groups |> super(query, opts) |> Enum.reverse()

    @impl Flicker.Searchable.Provider
    def to_result(record, group, context),
      do: record |> super(group, context) |> Map.update!(:meta, &Map.put(&1, :custom, true))

    def href(album, prefix), do: "#{prefix}/#{album.id}"
  end

  defmodule Flicker.SearchableProviderTest.ArtistsOnly do
    @moduledoc false

    use Flicker.Searchable.Provider, domains: [Dev.Music]

    @impl Flicker.Searchable.Provider
    def resources(opts), do: opts |> super() |> List.delete(Dev.Music.Album)
  end

  defmodule Flicker.SearchableProviderTest do
    use ExUnit.Case, async: true

    alias Dev.Music.{Album, Artist, Genre}
    alias Dev.Providers.GlobalSearch
    alias Flicker.Query

    @moduletag :ash

    @actor %{label: nil}

    defp search(text, opts \\ []) do
      query = Query.parse(text, GlobalSearch.facets())
      {:ok, results} = GlobalSearch.search(query, Keyword.merge([actor: @actor], opts))
      results
    end

    defp groups(results), do: results |> Enum.map(& &1.group) |> Enum.dedup()

    test "discovers only the domain's searchable resources" do
      assert Flicker.Searchable.Provider.resources(domains: [Dev.Music]) |> Enum.sort() == [Album, Artist]
    end

    test "groups follow each resource's order, at most five results to a group" do
      results = search("Casey")

      assert groups(results) == ["Albums", "Artists"]
      assert results |> Enum.frequencies_by(& &1.group) |> Map.values() |> Enum.all?(&(&1 <= 5))
    end

    test "results carry the declared label, sublabel, icon, and href" do
      [album | _rest] = search("Casey Cassidy's Album 1")

      assert album.label == "Casey Cassidy's Album 1"
      assert album.sublabel =~ "tracks"
      assert album.meta.icon == "disc"
      assert album.meta.href == "/records/album/#{album.meta.record.id}"
      assert album.value == "album:#{album.meta.record.id}"
    end

    test "an exact reference puts its record first and its group ahead of the others" do
      [first | _rest] = results = search("Casey Cassidy")

      assert first.label == "Casey Cassidy"
      assert first.meta.exact
      assert groups(results) == ["Artists", "Albums"]
    end

    test "every read runs as the actor, so policies hide records" do
      labels = "Casey" |> search() |> Enum.filter(&(&1.group == "Artists")) |> Enum.map(& &1.meta.record.label)

      assert labels != []
      assert Enum.all?(labels, &is_nil/1)

      assert "Alex"
             |> search(actor: %{label: "indie"})
             |> Enum.any?(&(&1.group == "Artists" and &1.meta.record.label == "indie"))
    end

    test "a shared scope facet filters each resource through its own path" do
      %{artists: [first_artist | _rest]} = Dev.Music.seed!()
      rock = Ash.get!(Genre, first_artist.genre_id, authorize?: false)
      results = search("genre:#{rock.id} ", group_limit: 50)

      assert groups(results) == ["Albums", "Artists"]

      for %{group: group, meta: %{record: record}} <- results do
        genre_id =
          case group do
            "Artists" -> record.genre_id
            "Albums" -> Ash.load!(record, :artist, authorize?: false).artist.genre_id
          end

        assert genre_id == rock.id
      end
    end

    test "facets/0 offers each scope as a facet over its related resource" do
      assert [%Flicker.Facet{key: :genre, label: "Genre", related: %{resource: Genre}}] = GlobalSearch.facets()
    end

    test "fetch/2 resolves values from several resources" do
      [artist | _rest] = search("Casey Cassidy")
      [album | _rest] = search("Casey Cassidy's Album 1")

      {:ok, fetched} = GlobalSearch.fetch([artist.value, album.value], actor: @actor)

      assert fetched |> Enum.map(& &1.value) |> Enum.sort() == Enum.sort([artist.value, album.value])
    end

    describe "taking over one provider callback (L2)" do
      alias Flicker.SearchableProviderTest.{ArtistsOnly, Overridden}

      test "an overridden rank/3 and to_result/3 build on the defaults" do
        {:ok, results} = Overridden.search(%Query{text: "Casey"}, actor: @actor)

        assert results |> Enum.map(& &1.group) |> Enum.dedup() == ["Artists", "Records"]
        assert Enum.all?(results, & &1.meta.custom)
      end

      test "present: overrides a resource's group, icon, and href, with an MFA href" do
        {:ok, results} = Overridden.search(%Query{text: "Casey Cassidy's Album 1"}, actor: @actor)
        album = Enum.find(results, &(&1.group == "Records"))

        assert album.meta.icon == "album"
        assert album.meta.href == "/x/#{album.meta.record.id}"
      end

      test "an overridden resources/1 leaves a resource out" do
        {:ok, results} = ArtistsOnly.search(%Query{text: "Casey"}, actor: @actor)

        assert results |> Enum.map(& &1.group) |> Enum.uniq() == ["Artists"]
      end
    end
  end
end
