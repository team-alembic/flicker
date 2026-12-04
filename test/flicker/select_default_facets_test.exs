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

    test "a changed default_facets list swaps the old default pill for the new one, keeps user pills and re-searches" do
      session = %{"default_facets" => [{:status, :active}]} |> visit_select() |> type("verified?:false Jo")

      assert_has(session, "[role='option']", text: "Joey Turner")
      refute_has(session, "[role='option']", text: "Jordan Blake")

      send(session.view.pid, {:set_default_facets, [{:status, :inactive}]})
      LiveViewTest.render_async(session.view, 2_000)

      assert_has(session, "[aria-label='Active filters'] [role='listitem']", text: "Inactive")
      refute_has(session, "[aria-label='Active filters'] [role='listitem']", text: "Active")
      assert_has(session, "[aria-label='Active filters'] [role='listitem']", text: "Verified?")
      assert_has(session, "[role='option']", text: "Jordan Blake")
      refute_has(session, "[role='option']", text: "Joey Turner")
    end

    test "Backspace in an empty input on a single select removes the last pill" do
      session = %{"default_facets" => [{:status, :active}]} |> visit_select() |> type("verified?:false ")

      assert_has(session, "[aria-label='Active filters'] [role='listitem']", text: "Verified?")

      session = backspace(session)
      refute_has(session, "[aria-label='Active filters'] [role='listitem']", text: "Verified?")
      assert_has(session, "[aria-label='Active filters'] [role='listitem']", text: "Active")
    end
  end
end
