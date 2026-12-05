defmodule Dev.Providers.GlobalSearch do
  @moduledoc """
  The dev playground's declaration-only global search: every `Dev.Music`
  resource that uses `Flicker.Searchable`, with a shared `genre:` scope facet.
  """

  use Flicker.Searchable.Provider,
    domains: [Dev.Music],
    scopes: [
      genre: [label: "Genre", resource: Dev.Music.Genre, search: [:name], option_label: :name]
    ]
end
