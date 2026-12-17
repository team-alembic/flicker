if Code.ensure_loaded?(Ash) do
  defmodule Flicker.Test.FacetSearchHostLive do
    @moduledoc """
    A host `LiveView` exercising `Flicker.search/1` end-to-end against
    `Flicker.Test.FacetArtist`/`Flicker.Test.FacetGenre` (Spec 003) — no
    selection semantics, just the emitted `%Flicker.Query{}`/filter.

    Test-support only; only compiled when `ash` is present.
    """

    use Phoenix.LiveView

    alias Flicker.Test.FacetDomain

    @impl true
    def mount(_params, session, socket) do
      actor = Map.get(session, "actor", %{label: nil})
      dispatch = Map.get(session, "dispatch", :debounce)
      on_invalid = Map.get(session, "on_invalid", :drop)
      count_facets = Map.get(session, "count_facets", false)
      facet_trigger = Map.get(session, "facet_trigger")
      open_editor_on_pick = Map.get(session, "open_editor_on_pick", true)

      recent_values =
        if Map.get(session, "recent_values", false) do
          Flicker.RecentValues.Ets.config()
        end

      FacetDomain.seed!()

      socket =
        socket
        |> assign(:actor, actor)
        |> assign(:dispatch, dispatch)
        |> assign(:on_invalid, on_invalid)
        |> assign(:count_facets, count_facets)
        |> assign(:facet_trigger, facet_trigger)
        |> assign(:open_editor_on_pick, open_editor_on_pick)
        |> assign(:recent_values, recent_values)
        |> assign(:last_query, nil)
        |> assign(:last_filter, nil)

      {:ok, socket}
    end

    @impl true
    def handle_info({:artist_query_changed, query, filter}, socket) do
      {:noreply, socket |> assign(:last_query, query) |> assign(:last_filter, filter)}
    end

    @impl true
    def render(assigns) do
      ~H"""
      <Flicker.search
        id="artist-search"
        resource={Flicker.Test.FacetArtist}
        actor={@actor}
        facets={
          [
            {:status, value_colors: %{active: "#16a34a"}, count: @count_facets},
            :genre,
            :verified?,
            :formed_on,
            {:play_count, type: :number_range}
          ]
        }
        on_change={:artist_query_changed}
        dispatch={@dispatch}
        on_invalid={@on_invalid}
        recent_values={@recent_values}
        facet_trigger={@facet_trigger}
        open_editor_on_pick={@open_editor_on_pick}
      />
      <p :if={@last_query} id="last-text">{@last_query.text}</p>
      <p :if={@last_query} id="last-facets">{inspect(@last_query.facets)}</p>
      <p :if={@last_filter} id="last-filter">{inspect(@last_filter)}</p>
      """
    end
  end
end
