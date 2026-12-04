if Code.ensure_loaded?(Ash) do
  defmodule Flicker.SelectDefaultFacetsTest do
    use Flicker.Test.ConnCase, async: false

    alias Phoenix.LiveViewTest

    @moduletag :ash

    defp visit_select(session) do
      build_conn()
      |> Plug.Test.init_test_session(Map.merge(%{"actor" => %{label: nil}}, session))
      |> visit("/facet-select")
    end

    defp type(session, text) do
      session.view
      |> LiveViewTest.element("#artist-picker-input")
      |> LiveViewTest.render_keyup(%{"value" => text})

      LiveViewTest.render_async(session.view, 2_000)
      session
    end

    defp backspace(session) do
      session.view |> LiveViewTest.element("#artist-picker") |> LiveViewTest.render_hook("remove_last", %{})
      session
    end

    test "a default_facets key that is not a facet raises, naming the key" do
      assert_raise ArgumentError, ~r/default_facets names :nope/, fn ->
        visit_select(%{"default_facets" => [{:nope, "x"}]})
      end
    end

    test "a default facet renders as a pill, with its label when one is given" do
      session = visit_select(%{"default_facets" => [{:status, :active}, {:genre, "some-id", "Indie Rock"}]})

      assert_has(session, "[role='listitem']", text: "Active")
      assert_has(session, "[role='listitem']", text: "Indie Rock")
      refute_has(session, "[role='listitem']", text: "some-id")
    end

    test "a related-facet pick shows the record's label on its pill, not its id" do
      session = visit_select(%{}) |> type("genre:Ind") |> click_button("Indie Rock")

      assert_has(session, "[aria-label='Active filters'] [role='listitem']", text: "Indie Rock")
      assert_has(session, "#artist-picker-input[value='']")
    end

    test "Backspace in an empty input removes the last chip before any pill" do
      session =
        %{"multiple" => true, "default_facets" => [{:status, :active}]}
        |> visit_select()
        |> type("Riley")
        |> click_button("Riley Rivers")

      assert_has(session, "button[aria-label='Remove Riley Rivers']")

      session = backspace(session)
      refute_has(session, "button[aria-label='Remove Riley Rivers']")
      assert_has(session, "[aria-label='Active filters'] [role='listitem']", text: "Active")

      session = backspace(session)
      refute_has(session, "[aria-label='Active filters']")
    end
  end
end
