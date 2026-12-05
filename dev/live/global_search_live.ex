defmodule Dev.Live.GlobalSearch do
  @moduledoc """
  Playground page for `Flicker.Searchable`: a palette over every `Dev.Music`
  resource that declares a `searchable` block, opening with a `genre:Rock` pill
  that Backspace or its X removes.
  """

  use Phoenix.LiveView

  import Dev.UI

  alias Dev.Providers.GlobalSearch

  @actor %{label: nil}

  @impl true
  @doc "Seeds `Dev.Music` and preselects the Rock genre."
  @spec mount(map(), map(), Phoenix.LiveView.Socket.t()) :: {:ok, Phoenix.LiveView.Socket.t()}
  def mount(_params, _session, socket) do
    %{artists: [first_artist | _rest]} = Dev.Music.seed!()
    rock = Ash.get!(Dev.Music.Genre, first_artist.genre_id, authorize?: false)

    {:ok,
     socket
     |> assign(:palette_open, false)
     |> assign(:actor, @actor)
     |> assign(:default_facets, [{:genre, rock.id, rock.name}])}
  end

  @impl true
  @doc "The trigger button."
  @spec handle_event(String.t(), map(), Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  def handle_event("open_palette", _params, socket), do: {:noreply, assign(socket, :palette_open, true)}

  @impl true
  @doc "The palette's `on_close`/`on_select` messages."
  @spec handle_info(atom() | {atom(), Flicker.Result.t()}, Phoenix.LiveView.Socket.t()) ::
          {:noreply, Phoenix.LiveView.Socket.t()}
  def handle_info(:palette_closed, socket), do: {:noreply, assign(socket, :palette_open, false)}

  def handle_info({:palette_selected, _result}, socket), do: {:noreply, assign(socket, :palette_open, false)}

  @impl true
  @doc "Renders the trigger button and the palette."
  @spec render(map()) :: Phoenix.LiveView.Rendered.t()
  def render(assigns) do
    assigns =
      assign(assigns, :example_code, ~S"""
      # In each resource:
      searchable do
        group "Albums"
        match [:title]
        label :title
        href fn album -> "/records/album/#{album.id}" end
        scope :genre, [:artist, :genre_id]
      end

      # Once, in the host:
      defmodule MyApp.GlobalSearch do
        use Flicker.Searchable.Provider,
          domains: [MyApp.Music],
          scopes: [genre: [label: "Genre", resource: MyApp.Music.Genre, search: [:name], option_label: :name]]
      end

      <Flicker.palette
        id="cmdk"
        source={MyApp.GlobalSearch}
        default_facets={[{:genre, @genre.id, @genre.name}]}
        actor={@current_user}
        open={@palette_open}
        on_close={:palette_closed}
        on_select={:palette_selected}
      />
      """)

    ~H"""
    <.page title="Global search" current_path="/global-search" spec="docs/specs/spec-025-searchable-resources.md">
      <:description>
        Every resource with a <code>searchable</code> block, in one ⌘K search. The palette opens scoped to
        <code>genre:Rock</code>; Backspace in the empty input or the pill's ✕ widens it. Type an artist's
        whole name, such as <code>Casey Cassidy</code>, to rank it first.
      </:description>

      <.code_example id="global-search-code" code={@example_code}>
        <button
          id="global-search-trigger"
          type="button"
          phx-click="open_palette"
          class="rounded-md border border-gray-300 px-3 py-2 text-sm text-gray-600 hover:bg-gray-50"
        >
          Open global search
        </button>
        <Flicker.palette
          id="cmdk"
          source={GlobalSearch}
          default_facets={@default_facets}
          actor={@actor}
          open={@palette_open}
          on_close={:palette_closed}
          on_select={:palette_selected}
        />
      </.code_example>
    </.page>
    """
  end
end
