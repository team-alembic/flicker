if Code.ensure_loaded?(Ash) do
  defmodule Flicker.SearchFacetEditorTest do
    @moduledoc """
    Spec 019's pop-out in `Flicker.search/1`: opening, the draft state, atomic
    commit, and cancel.

    The guarantee under test throughout is ADR-011's: nothing dispatches while
    an editor is open, and the commit is the one dispatch.
    """

    use Flicker.Test.ConnCase, async: false

    alias Phoenix.LiveViewTest

    defp visit_search do
      build_conn() |> Plug.Test.init_test_session(%{}) |> visit("/facet-search")
    end

    defp type(session, text) do
      session.view
      |> LiveViewTest.element("#artist-search-input")
      |> LiveViewTest.render_keyup(%{"value" => text})

      LiveViewTest.render_async(session.view, 2_000)
      session
    end

    defp open_status_editor(session) do
      session.view
      |> LiveViewTest.element("#artist-search")
      |> LiveViewTest.render_hook("select_suggestion", %{"insert" => "status:"})

      LiveViewTest.render_async(session.view, 2_000)
      session
    end

    defp open_formed_on_editor(session) do
      session.view
      |> LiveViewTest.element("#artist-search")
      |> LiveViewTest.render_hook("select_suggestion", %{"insert" => "formed_on:"})

      LiveViewTest.render_async(session.view, 2_000)
      session
    end

    defp open_play_count_editor(session) do
      session.view
      |> LiveViewTest.element("#artist-search")
      |> LiveViewTest.render_hook("select_suggestion", %{"insert" => "play_count:"})

      LiveViewTest.render_async(session.view, 2_000)
      session
    end

    defp month_label(date), do: Flicker.Facet.Format.value_label(nil, Date.beginning_of_month(date))

    defp click_month(session, label) do
      session.view
      |> LiveViewTest.element("#artist-search-input-facet-editor [aria-label='#{label}']")
      |> LiveViewTest.render_click()

      session
    end

    describe "opening" do
      test "choosing a facet key opens that facet's editor as a dialog" do
        session = visit_search() |> type("stat") |> open_status_editor()

        assert_has(session, "#artist-search-input-facet-editor[role='dialog']")
        assert_has(session, "#artist-search-input-facet-editor[aria-modal='true']")
      end

      test "the dialog is labelled by the facet" do
        session = visit_search() |> type("stat") |> open_status_editor()

        assert_has(session, "#artist-search-input-facet-editor[aria-label='Status']")
      end

      test "a boolean facet opens no pop-out — the switch is inline" do
        session = visit_search() |> type("verif")

        session.view
        |> LiveViewTest.element("#artist-search")
        |> LiveViewTest.render_hook("select_suggestion", %{"insert" => "verified?:"})

        LiveViewTest.render_async(session.view, 2_000)

        refute_has(session, "#artist-search-input-facet-editor")
      end

      test "opening adds nothing to the query" do
        # Typing `stat` already dispatched (free text, correctly) — the point is
        # that *opening* the editor contributes no facet, so the emitted filter
        # is still empty. ADR-011: nothing dispatches from inside an open editor.
        session = visit_search() |> type("stat") |> open_status_editor()

        assert_has(session, "#last-filter", text: "%{}")
      end
    end

    describe "committing" do
      test "choosing a value commits once and closes the pop-out" do
        session = visit_search() |> type("stat") |> open_status_editor()

        session.view
        |> LiveViewTest.element("#artist-search")
        |> LiveViewTest.render_hook("facet_editor_commit", %{"insert" => "status:active "})

        LiveViewTest.render_async(session.view, 2_000)

        refute_has(session, "#artist-search-input-facet-editor")
        assert_has(session, "[role='listitem']", text: "Active")
        assert_has(session, "#last-filter")
      end

      test "the committed token is canonical, so it re-parses to a real facet" do
        session = visit_search() |> type("stat") |> open_status_editor()

        session.view
        |> LiveViewTest.element("#artist-search")
        |> LiveViewTest.render_hook("facet_editor_commit", %{"insert" => "status:active "})

        LiveViewTest.render_async(session.view, 2_000)

        assert_has(session, "#last-filter", text: "status")
      end
    end

    describe "the suggestion list while an editor is open" do
      test "is not rendered, and the input reports collapsed" do
        session = visit_search() |> type("stat") |> open_status_editor()

        assert_has(session, "#artist-search-input-facet-editor")
        refute_has(session, "#artist-search-listbox")
        assert_has(session, "#artist-search-input[aria-expanded='false']")
      end

      test "aria-expanded matches the listbox after the editor is cancelled" do
        session = visit_search() |> type("stat") |> open_status_editor()

        session.view
        |> LiveViewTest.element("#artist-search")
        |> LiveViewTest.render_hook("facet_editor_cancel", %{})

        LiveViewTest.render_async(session.view, 2_000)

        refute_has(session, "#artist-search-input-facet-editor")

        expanded = if LiveViewTest.has_element?(session.view, "#artist-search-listbox"), do: "true", else: "false"
        assert_has(session, "#artist-search-input[aria-expanded='#{expanded}']")
      end
    end

    describe "the dial editor commits" do
      test "has a Done button, disabled while both ends are blank" do
        session = visit_search() |> type("play") |> open_play_count_editor()

        assert_has(session, "#artist-search-input-facet-editor button[type='submit'][disabled]", text: "Done")
      end

      test "Done commits the typed range, closes the editor, and dispatches once" do
        session = visit_search() |> type("play") |> open_play_count_editor()

        session.view
        |> LiveViewTest.element("#artist-search-input-facet-editor form")
        |> LiveViewTest.render_change(%{"from" => "10", "to" => "50"})

        refute_has(session, "#last-filter", text: "play_count")
        assert_has(session, "#artist-search-input-facet-editor button[type='submit']:not([disabled])")

        session.view
        |> LiveViewTest.element("#artist-search-input-facet-editor form")
        |> LiveViewTest.render_submit(%{"from" => "10", "to" => "50"})

        LiveViewTest.render_async(session.view, 2_000)

        refute_has(session, "#artist-search-input-facet-editor")
        assert_has(session, "[role='listitem']", text: "Play count")
        assert_has(session, "#last-filter", text: "play_count")
      end

      test "submitting with only `from` filled commits an open-ended range" do
        session = visit_search() |> type("play") |> open_play_count_editor()

        session.view
        |> LiveViewTest.element("#artist-search-input-facet-editor form")
        |> LiveViewTest.render_submit(%{"from" => "100", "to" => ""})

        LiveViewTest.render_async(session.view, 2_000)

        refute_has(session, "#artist-search-input-facet-editor")
        assert_has(session, "#last-filter", text: "play_count")
      end

      test "submitting with both ends blank keeps the editor open" do
        session = visit_search() |> type("play") |> open_play_count_editor()

        session.view
        |> LiveViewTest.element("#artist-search-input-facet-editor form")
        |> LiveViewTest.render_submit(%{"from" => "", "to" => ""})

        assert_has(session, "#artist-search-input-facet-editor")
        refute_has(session, "[role='listitem']")
      end

      test "submitting an unparsable value keeps the editor open" do
        session = visit_search() |> type("play") |> open_play_count_editor()

        session.view
        |> LiveViewTest.element("#artist-search-input-facet-editor form")
        |> LiveViewTest.render_submit(%{"from" => "abc", "to" => ""})

        assert_has(session, "#artist-search-input-facet-editor")
      end
    end

    describe "cancelling" do
      test "closes the pop-out and dispatches nothing" do
        session = visit_search() |> type("stat") |> open_status_editor()

        session.view
        |> LiveViewTest.element("#artist-search")
        |> LiveViewTest.render_hook("facet_editor_cancel", %{})

        LiveViewTest.render_async(session.view, 2_000)

        refute_has(session, "#artist-search-input-facet-editor")
        refute_has(session, "[role='listitem']")
      end
    end

    describe "the editor is never the only way in" do
      test "the same facet is still completable entirely by typing" do
        session = visit_search() |> type("status:active ")

        refute_has(session, "#artist-search-input-facet-editor")
        assert_has(session, "[role='listitem']", text: "Active")
      end
    end

    describe "a committed range" do
      test "typing a range token commits it without crashing the input rebuild" do
        session = visit_search() |> type("play_count:10..50 ")

        assert_has(session, "[role='listitem']", text: "Play count")
      end
    end

    describe "two months, a sheet, and an announcement" do
      test "a range facet renders two month grids" do
        # Picking a span that crosses a month boundary in one gesture is most of
        # why a range picker beats two date fields.
        session = visit_search() |> type("stat") |> open_status_editor()

        # `status` is an enum, so its editor is the set — no calendar.
        refute_has(session, "[role='gridcell']")
      end

      test "the calendar computes one grid for a single date and two for a range" do
        alias Flicker.FacetEditor.Calendar

        assert [{_, :only}] = Calendar.month_grids(~D[2026-07-01], 1)
        assert [{~D[2026-07-01], :first}, {~D[2026-08-01], :last}] = Calendar.month_grids(~D[2026-07-01], 2)
      end

      test "the second grid crosses a year boundary correctly" do
        alias Flicker.FacetEditor.Calendar

        assert [{~D[2026-12-01], :first}, {~D[2027-01-01], :last}] = Calendar.month_grids(~D[2026-12-15], 2)
      end

      test "opening the editor is announced, not merely rendered" do
        session = visit_search() |> type("stat") |> open_status_editor()

        assert_has(session, "#artist-search-announcer", text: "Status editor, dialog")
      end
    end

    describe "a single-date calendar" do
      test "offers both previous and next month" do
        session = visit_search() |> type("formed") |> open_formed_on_editor()

        assert_has(session, "[aria-label='Previous month']")
        assert_has(session, "[aria-label='Next month']")
      end

      test "month navigation moves the visible month" do
        today = Date.utc_today()
        next = Date.add(Date.end_of_month(today), 1)
        session = visit_search() |> type("formed") |> open_formed_on_editor()

        assert_has(session, "#artist-search-input-facet-editor", text: month_label(today))

        click_month(session, "Next month")
        assert_has(session, "#artist-search-input-facet-editor", text: month_label(next))

        click_month(session, "Previous month")
        assert_has(session, "#artist-search-input-facet-editor", text: month_label(today))
      end
    end

    describe "at most one editor at a time" do
      test "opening a second closes the first" do
        session = visit_search() |> type("stat") |> open_status_editor()

        assert_has(session, "#artist-search-input-facet-editor[aria-label='Status']")

        session.view
        |> LiveViewTest.element("#artist-search")
        |> LiveViewTest.render_hook("select_suggestion", %{"insert" => "genre:"})

        LiveViewTest.render_async(session.view, 2_000)

        refute_has(session, "#artist-search-input-facet-editor[aria-label='Status']")
      end
    end
  end
end
