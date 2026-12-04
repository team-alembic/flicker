if Code.ensure_loaded?(Ash) do
  defmodule Flicker.FacetSuggestReadActionTest do
    use ExUnit.Case, async: false

    alias Flicker.{Facet, FacetSuggest}
    alias Flicker.Test.{FacetDomain, FacetGenre}

    @actor %{label: "major"}

    defp genre_facet(related_opts) do
      %Facet{
        key: :genre,
        label: "Genre",
        related: Map.merge(%{resource: FacetGenre, search: [:name], option_label: :name}, related_opts)
      }
    end

    setup do
      FacetDomain.seed!()
      :ok
    end

    test "related_search/3 reads through the primary read action by default" do
      assert {:ok, suggestions} = FacetSuggest.related_search(genre_facet(%{}), "", actor: @actor)
      assert "Major Pop" in Enum.map(suggestions, & &1.label)
    end

    test "related_search/3 passes the related facet's :read_action to the provider" do
      assert {:ok, suggestions} =
               FacetSuggest.related_search(genre_facet(%{read_action: :unlabelled}), "", actor: @actor)

      labels = Enum.map(suggestions, & &1.label)
      assert "Indie Rock" in labels
      refute "Major Pop" in labels
    end
  end
end
