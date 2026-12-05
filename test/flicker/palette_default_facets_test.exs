if Code.ensure_loaded?(Ash) do
  defmodule Flicker.PaletteDefaultFacetsTest do
    use Flicker.Test.ConnCase, async: true

    import Flicker.Test.Helpers

    alias Phoenix.LiveViewTest

    @moduletag :ash

    defp visit_global(conn, session \\ %{}) do
      conn |> Plug.Test.init_test_session(session) |> visit("/global-search")
    end

    defp backspace(session) do
      session.view |> LiveViewTest.element("#cmdk-select") |> LiveViewTest.render_hook("remove_last", %{})
      session
    end

    test "the palette opens with the preselected pill, showing its label", %{conn: conn} do
      session = visit_global(conn)

      assert_has(session, "#cmdk-select [role='listitem']", text: "Rock")
      refute_has(session, "#cmdk-select [role='listitem']", text: "Jazz")
    end

    test "searches two searchable resources, scoped by the preselected pill", %{conn: conn} do
      session = conn |> visit_global() |> type_search("cmdk-select-input", "Casey")

      assert_has(session, "[role='option']", text: "Casey Cassidy")
      assert_has(session, "[role='option']", text: "Casey Cassidy's Album 1")
      assert_has(session, "#cmdk-select", text: "Artists")
      assert_has(session, "#cmdk-select", text: "Albums")
    end

    test "the pill keeps records of other genres out until it is removed", %{conn: conn} do
      session = conn |> visit_global() |> type_search("cmdk-select-input", "Riley")
      refute_has(session, "[role='option']", text: "Riley Cassidy")

      session = session |> click_button("Remove Genre Rock") |> type_search("cmdk-select-input", "Riley")
      assert_has(session, "[role='option']", text: "Riley Cassidy")
    end

    test "removing the pill with its X widens the search", %{conn: conn} do
      session = conn |> visit_global() |> click_button("Remove Genre Rock")

      refute_has(session, "#cmdk-select [role='listitem']", text: "Rock")
    end

    test "Backspace in an empty input removes the last pill", %{conn: conn} do
      session = conn |> visit_global() |> backspace()

      refute_has(session, "#cmdk-select [role='listitem']", text: "Rock")
    end

    test "Backspace leaves pills alone while the input has text", %{conn: conn} do
      session = conn |> visit_global() |> type_search("cmdk-select-input", "Casey") |> backspace()

      assert_has(session, "#cmdk-select [role='listitem']", text: "Rock")
    end

    test "a removed pill comes back the next time the palette opens", %{conn: conn} do
      session =
        conn
        |> visit_global()
        |> backspace()
        |> click_button("Close")
        |> click_button("Open palette")

      assert_has(session, "#cmdk-select [role='listitem']", text: "Rock")
    end
  end
end
