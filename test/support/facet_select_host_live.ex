if Code.ensure_loaded?(Ash) do
  defmodule Flicker.Test.FacetSelectHostLive do
    @moduledoc """
    A host `LiveView` exercising the `facets` attr on `Flicker.select/1`
    end-to-end against `Flicker.Test.FacetArtist` (Spec 003) — key/value
    facet suggestions inside the same listbox a record search would use.

    Test-support only; only compiled when `ash` is present.
    """

    use Phoenix.LiveView

    alias Flicker.Test.FacetDomain

    @impl true
    def mount(_params, session, socket) do
      actor = Map.get(session, "actor", %{label: nil})
      facet_trigger = Map.get(session, "facet_trigger")

      FacetDomain.seed!()

      socket =
        socket
        |> assign(:actor, actor)
        |> assign(:selected_result, :none)
        |> assign(:facet_trigger, facet_trigger)
        |> assign(:multiple, Map.get(session, "multiple", false))
        |> assign(:default_facets, Map.get(session, "default_facets", []))

      {:ok, socket}
    end

    @impl true
    def handle_info({:set_default_facets, default_facets}, socket) do
      {:noreply, assign(socket, :default_facets, default_facets)}
    end

    def handle_info({:artist_selected, result}, socket) do
      {:noreply, assign(socket, :selected_result, result)}
    end

    defp selection_text(nil), do: "cleared"

    defp selection_text(results) when is_list(results), do: Enum.map_join(results, ", ", & &1.label)

    defp selection_text(result), do: result.label

    @impl true
    def render(assigns) do
      ~H"""
      <Flicker.select
        id="artist-picker"
        resource={Flicker.Test.FacetArtist}
        actor={@actor}
        search={[:name]}
        option_label={:name}
        facets={[:status, :genre, :verified?]}
        facet_trigger={@facet_trigger}
        multiple={@multiple}
        default_facets={@default_facets}
        on_select={:artist_selected}
      />
      <p :if={@selected_result != :none} id="selection">
        {selection_text(@selected_result)}
      </p>
      """
    end
  end
end
