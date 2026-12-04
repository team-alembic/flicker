if Code.ensure_loaded?(Ash) do
  defmodule Flicker.Test.GlobalSearchHostLive do
    @moduledoc """
    A host `LiveView` for `Flicker.palette/1` over `Dev.Providers.GlobalSearch`,
    opening with the Rock genre preselected as a `genre:` pill.
    """

    use Phoenix.LiveView

    alias Dev.Providers.GlobalSearch

    @impl true
    def mount(_params, session, socket) do
      # Other suites create their own genres named "Rock", so the seeded one is
      # found through the first seeded artist, whose genre it is.
      %{artists: [first_artist | _rest]} = Dev.Music.seed!()
      rock = Ash.get!(Dev.Music.Genre, first_artist.genre_id, authorize?: false)

      socket =
        socket
        |> assign(:palette_open, Map.get(session, "open", true))
        |> assign(
          :default_facets,
          Map.get(session, "default_facets", [{:genre, rock.id, rock.name}])
        )

      {:ok, socket}
    end

    @impl true
    def handle_event("open_palette", _params, socket), do: {:noreply, assign(socket, :palette_open, true)}

    @impl true
    def handle_info(:palette_closed, socket), do: {:noreply, assign(socket, :palette_open, false)}

    def handle_info({:palette_selected, _result}, socket), do: {:noreply, assign(socket, :palette_open, false)}

    @impl true
    def render(assigns) do
      ~H"""
      <button type="button" phx-click="open_palette">Open palette</button>
      <Flicker.palette
        id="cmdk"
        source={GlobalSearch}
        default_facets={@default_facets}
        actor={%{label: nil}}
        open={@palette_open}
        on_close={:palette_closed}
        on_select={:palette_selected}
      />
      """
    end
  end
end
