defmodule Flicker.Test.Router do
  @moduledoc """
  The test-support router — routes the single host page PhoenixTest drives.
  """

  use Phoenix.Router

  import Phoenix.LiveView.Router

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(:fetch_session)
  end

  scope "/" do
    pipe_through(:browser)

    live("/", Flicker.Test.HostLive)
    live("/multi", Flicker.Test.MultiHostLive)
    live("/palette", Flicker.Test.PaletteHostLive)

    if Code.ensure_loaded?(Ash) do
      live("/ash", Flicker.Test.AshHostLive)
      live("/facet-search", Flicker.Test.FacetSearchHostLive)
      live("/facet-select", Flicker.Test.FacetSelectHostLive)
      live("/palette-facets", Flicker.Test.PaletteFacetsHostLive)
      live("/global-search", Flicker.Test.GlobalSearchHostLive)

      if Code.ensure_loaded?(Cinder) do
        live("/cinder-interop", Dev.Live.CinderInterop)
      end
    end

    if Code.ensure_loaded?(AshPhoenix.Form) do
      live("/ash-phoenix-form", Flicker.Test.AshPhoenixFormHostLive)
    end
  end
end
