defmodule Flicker.FacetSuggest do
  @moduledoc """
  Shared facet-suggestion machinery ([Spec 003](https://github.com/team-alembic/flicker/blob/main/docs/specs/spec-003-faceted-search.md)) —
  the pure functions both `Flicker.search/1` and the `facets` attr on
  `Flicker.select/1` call to turn a `Flicker.CursorContext` classification
  into a suggestion list, and to splice a chosen suggestion back into the
  typed text.

  This is the "same machinery" the spec calls for: neither component
  reimplements key/value suggestion filtering or token replacement, they
  both drive this module off `Flicker.CursorContext.classify/3`.

  Every suggestion is a `Flicker.Result` — reusing the same display struct
  the record-search listbox already renders — tagged
  `meta: %{flicker_facet: true, insert: text}`: `:insert` is the literal
  text that replaces the current token when the suggestion is chosen
  (`"status:"` for a key suggestion, `"status:active "` for a value one).
  A caller distinguishes a facet suggestion from an ordinary record result
  by checking `result.meta[:flicker_facet]`.
  """

  alias Flicker.{CursorContext, Facet, Result, Trigger}

  @typedoc "A facet suggestion — a `Flicker.Result` tagged for token insertion."
  @type suggestion :: Result.t()

  @doc """
  Classifies `text` against `facets` at `cursor` — a UTF-16 code-unit
  offset, exactly what a real `<input>`'s `selectionStart` reports.

  Both components' colocated hooks report the real caret position on
  every keystroke/click/selection change (Spec 003's cursor-tracking
  follow-up, now closed) — `cursor` is that reported value, converted to
  the codepoint offset `Flicker.CursorContext.classify/3` expects via
  `Flicker.CursorContext.from_utf16_offset/2`.

  `cursor` defaults to (and an explicit `nil` also falls back to) the end
  of `text` — the documented fallback for the dead render / very first
  event, before the hook has reported a real position yet. Mid-token
  editing (moving the caret back into an already-typed token) is
  otherwise classified exactly where the caret sits, not "at the end" —
  `Flicker.CursorContext` itself has always supported arbitrary cursor
  positions and is exercised at every position by its own unit/property
  tests; this function is what threads a real one into it.

  `trigger` is a `Flicker.Trigger` (Spec 024) or `nil` — with one configured,
  facet-key suggestions only fire for a token opening with a trigger grapheme.
  """
  @spec classify(String.t(), [Facet.t()], non_neg_integer() | nil, Trigger.t() | nil) ::
          CursorContext.t()
  def classify(text, facets, cursor \\ nil, trigger \\ nil)

  def classify(text, facets, nil, trigger) do
    CursorContext.classify(text, String.length(text), facets, trigger)
  end

  def classify(text, facets, cursor, trigger) when is_integer(cursor) do
    CursorContext.classify(text, CursorContext.from_utf16_offset(text, cursor), facets, trigger)
  end

  @doc """
  The facets in play for the token under `cursor` — the whole registry, or just
  the scope of the trigger that token opens with (Spec 024).

  `Flicker.CursorContext.classify/4` applies this scoping internally to decide
  *what* the cursor is typing; a caller needs it again to build the suggestion
  list itself, and getting it from here rather than from the returned state
  keeps `Flicker.CursorContext.t/0` unchanged and every existing `case` over it
  exhaustive.

  Falls back to the whole registry when no trigger is configured, or when the
  current token doesn't open with one — in the latter case the caller is in
  `{:value, _, _}` or `:text`, neither of which lists keys.

  ## Examples

      iex> facets = [Flicker.Facet.new(key: :worker), Flicker.Facet.new(key: :tag)]
      ...>
      ...> Flicker.FacetSuggest.scoped_facets("@wor", facets, nil, %{"@" => [:worker]})
      ...> |> Enum.map(& &1.key)
      [:worker]

      iex> facets = [Flicker.Facet.new(key: :worker), Flicker.Facet.new(key: :tag)]
      ...>
      ...> Flicker.FacetSuggest.scoped_facets("wor", facets, nil, %{"@" => [:worker]})
      ...> |> Enum.map(& &1.key)
      [:worker, :tag]
  """
  @spec scoped_facets(String.t(), [Facet.t()], non_neg_integer() | nil, Trigger.t() | nil) :: [
          Facet.t()
        ]
  def scoped_facets(text, facets, cursor, trigger)

  def scoped_facets(_text, facets, _cursor, nil), do: facets

  def scoped_facets(text, facets, cursor, trigger) do
    codepoint_cursor =
      if is_integer(cursor),
        do: CursorContext.from_utf16_offset(text, cursor),
        else: String.length(text)

    {start, _stop} = CursorContext.token_bounds(text, codepoint_cursor)

    case String.at(text, start) do
      nil -> facets
      grapheme -> Trigger.scope(trigger, grapheme, facets) || facets
    end
  end

  @doc """
  Facet-key suggestions matching `prefix` — 'stat' → 'status:'.

  Filters `facets` to those whose key starts with `prefix` (case-sensitive,
  matching how facet keys are typed) and maps each to a suggestion whose
  `:insert` is `"<key>:"` — landing the cursor right after the operator, so
  the very next classification is `{:value, facet, ""}`.
  """
  @spec key_suggestions(String.t(), [Facet.t()]) :: [suggestion()]
  def key_suggestions(prefix, facets) do
    facets
    |> Enum.filter(&String.starts_with?(Atom.to_string(&1.key), prefix))
    |> Enum.map(&key_suggestion/1)
  end

  defp key_suggestion(facet) do
    key_text = "#{facet.key}:"

    %Result{
      value: key_text,
      label: key_text,
      sublabel: facet.label,
      meta: %{flicker_facet: true, insert: key_text}
    }
  end

  @doc """
  Value suggestions for `facet`'s closed value set, filtered by `prefix`.

  Two facet types have a closed set to suggest from (Spec 003's type
  table):

    * `:enum` — the picklist in `:values`, filtered by `prefix` against the
      value's own key or label (case-insensitive substring).
    * `:boolean` — the fixed pair `true` / `false`, filtered by `prefix`
      (case-insensitive) against each literal's own text — `"f"` suggests
      only `false`.

  Returns `[]` for any other facet type — a plain string/numeric/date
  facet has no closed picklist (a relationship facet's values come from
  `related_search/4` instead).
  """
  @spec enum_value_suggestions(Facet.t(), String.t()) :: [suggestion()]
  def enum_value_suggestions(%Facet{type: :enum, value_labels: value_labels, key: key} = facet, prefix) do
    downcased_prefix = String.downcase(prefix)

    facet
    |> candidate_values()
    |> Enum.filter(&value_matches?(&1, value_labels, downcased_prefix))
    |> Enum.map(&enum_suggestion(key, &1, value_labels))
  end

  def enum_value_suggestions(%Facet{type: :boolean, key: key} = facet, prefix) do
    downcased_prefix = String.downcase(prefix)

    facet
    |> candidate_values()
    |> Enum.filter(&String.starts_with?(to_string(&1), downcased_prefix))
    |> Enum.map(&boolean_suggestion(key, &1))
  end

  def enum_value_suggestions(_facet, _prefix), do: []

  # The candidate list comes from `Flicker.Facet.value_source/1`, so "what are
  # this facet's values" has one definition shared with Spec 019's editors and
  # Spec 021's counts. Filtering stays here rather than being delegated to the
  # provider: this matches a prefix against the value's *key or* its label,
  # which is deliberately more generous than `Flicker.Providers.Static`'s own
  # label-only matching, and losing that would regress typeahead.
  defp candidate_values(facet) do
    case Facet.value_source(facet) do
      {Flicker.Providers.Static, results: results} -> Enum.map(results, & &1.value)
      _other -> []
    end
  end

  defp boolean_suggestion(key, value) do
    label = to_string(value)
    insert = "#{key}:#{label} "

    %Result{
      value: "#{key}:#{label}",
      label: label,
      sublabel: nil,
      meta: %{flicker_facet: true, insert: insert}
    }
  end

  defp value_matches?(value, value_labels, downcased_prefix) do
    label = Map.get(value_labels || %{}, value, to_string(value))

    String.contains?(String.downcase(label), downcased_prefix) or
      String.contains?(String.downcase(to_string(value)), downcased_prefix)
  end

  defp enum_suggestion(key, value, value_labels) do
    label = Map.get(value_labels || %{}, value, to_string(value))
    insert = "#{key}:#{quote_if_needed(to_string(value))} "

    %Result{
      value: "#{key}:#{value}",
      label: label,
      sublabel: nil,
      meta: %{flicker_facet: true, insert: insert}
    }
  end

  if Code.ensure_loaded?(Ash) do
    alias Flicker.{Provider, Query}

    @doc """
    Runs the nested, actor-scoped search for a relationship facet's values
    (Spec 003) — a plain `Flicker.Providers.AshResource` search over
    `facet.related.resource`, filtered by `prefix`, honouring `actor` and
    `tenant` (ADR-004): a record the actor can't read never appears as a
    facet-value suggestion.

    Only compiles when `ash` is present (ADR-006) — a relationship facet's
    `:related` is itself an Ash-only concept.
    """
    @spec related_search(Facet.t(), String.t(), keyword()) ::
            {:ok, [suggestion()]} | {:error, term()}
    def related_search(%Facet{related: %{resource: resource} = related, key: key}, prefix, opts) do
      provider_opts =
        Enum.reject(
          [
            resource: resource,
            search: related.search,
            option_label: related.option_label,
            read_action: related[:read_action]
          ],
          fn {_key, value} -> is_nil(value) end
        )

      provider = {Flicker.Providers.AshResource, provider_opts}

      with {:ok, results} <- Provider.run_search(provider, %Query{text: prefix}, opts) do
        {:ok, Enum.map(results, &related_suggestion(key, &1))}
      end
    end

    defp related_suggestion(key, %Result{value: value, label: label}) do
      insert = "#{key}:#{quote_if_needed(to_string(value))} "

      %Result{
        value: label,
        label: label,
        sublabel: nil,
        meta: %{flicker_facet: true, insert: insert, facet_value: {key, to_string(value), label}}
      }
    end
  end

  defp quote_if_needed(value) do
    if String.contains?(value, [" ", "\""]) do
      ~s("#{String.replace(value, "\"", "\\\"")}")
    else
      value
    end
  end

  @doc """
  Splices `replacement` in for the token at `cursor` (a UTF-16 code-unit
  offset, same convention as `classify/3`) — the token boundary is found
  the same quote-aware way `CursorContext.classify/3` finds it
  (`CursorContext.token_bounds/2`), so a token that is a double-quoted
  span containing whitespace (`worker:"Casey N`) is replaced whole rather
  than just its trailing word, and anything *after* the replaced token
  (free text, or another facet token) survives untouched — completing a
  token the cursor was moved back into (mid-token editing, Spec 003's
  cursor-tracking follow-up, now closed) never clobbers what follows it.

  `cursor` defaults to (and an explicit `nil` also falls back to) the end
  of `text`, same fallback `classify/3` documents — every existing caller
  that picks a suggestion right after typing it (the overwhelming common
  case) needs nothing else.

  ## Examples

      iex> Flicker.FacetSuggest.replace_current_token("status:acti", "status:active ")
      "status:active "

      iex> Flicker.FacetSuggest.replace_current_token("foo bar stat", "status:")
      "foo bar status:"

  A Spec 024 trigger grapheme is part of the token, so it disappears as a
  consequence of replacing the token — there is no stripping step, and no way
  for `@` to end up in the query:

      iex> Flicker.FacetSuggest.replace_current_token("@stat", "status:")
      "status:"

      iex> Flicker.FacetSuggest.replace_current_token(~s(worker:"Casey N), "worker:123 ")
      "worker:123 "

      iex> Flicker.FacetSuggest.replace_current_token(
      ...>   "status:acti tier:legendary",
      ...>   "status:active ",
      ...>   10
      ...> )
      "status:active tier:legendary"
  """
  @spec replace_current_token(String.t(), String.t(), non_neg_integer() | nil) :: String.t()
  def replace_current_token(text, replacement, cursor \\ nil)

  def replace_current_token(text, replacement, nil) do
    splice_token(text, replacement, String.length(text))
  end

  def replace_current_token(text, replacement, cursor) when is_integer(cursor) do
    splice_token(text, replacement, CursorContext.from_utf16_offset(text, cursor))
  end

  defp splice_token(text, replacement, codepoint_cursor) do
    {start, stop} = CursorContext.token_bounds(text, codepoint_cursor)
    prefix = String.slice(text, 0, start)
    suffix = String.slice(text, stop, String.length(text) - stop)
    prefix <> join_replacement(replacement, suffix)
  end

  # `replacement` always carries its own trailing space (a completed
  # key/value suggestion moves the cursor past it, ready for the next
  # token) — when the token being completed isn't the last one, `suffix`
  # already starts with the whitespace that used to separate it from what
  # follows, so appending both verbatim would double it up
  # (`"status:active " <> " tier:legendary"`). Collapsing that one
  # accidental extra space is the only normalisation this does; anything
  # else about `suffix` (its own tokens, quoting) is untouched.
  defp join_replacement(replacement, suffix) do
    if String.ends_with?(replacement, " ") and String.starts_with?(suffix, " ") do
      replacement <> String.slice(suffix, 1, String.length(suffix) - 1)
    else
      replacement <> suffix
    end
  end

  @doc """
  Resolves the facet registry `Flicker.select/1`'s `facets:` attr and
  `Flicker.search/1` share.

  Precedence:

    * `resource:` set (Tier 1) — `facets:` is a list of bare keys /
      `{key, overrides}` pairs, expanded by
      `Flicker.Providers.AshResource.facets/1`.
    * `source:` set (Tier 2) to a provider that implements the optional
      `c:Flicker.Provider.facets/0` callback — that provider's own facet
      registry.
    * `facets:` already a list of `Flicker.Facet` structs — used as-is (a
      hand-built registry, no resource/provider introspection).
    * anything else — `[]` (no facets configured).
  """
  @spec resolve_facets(map()) :: [Facet.t()]

  # Explicit `%Facet{}` structs always win, even alongside `resource:` — a
  # caller who builds their own registry by hand is opting out of Ash
  # derivation for it, so this clause must be checked before the `resource:`
  # one below (clause order matters here: matching is top-to-bottom).
  # Without this precedence, `%{resource: resource, facets: [%Facet{} | _]}`
  # would be sent into `AshResource.facets/1`, which expects atom specs /
  # `{key, overrides}` pairs, not already-built structs, and can crash.
  def resolve_facets(%{facets: [%Facet{} | _] = facets}), do: facets

  # `resource:` (Tier 1) is itself an Ash-only concept — `AshResource.facets/1`
  # only compiles when `ash` is present (ADR-006). Without `ash`, this clause
  # doesn't exist at all, so a `resource:` assign falls through to the plain
  # `[]` clause below instead of referencing an undefined function.
  if Code.ensure_loaded?(Ash) do
    def resolve_facets(%{resource: resource, facets: facets}) when not is_nil(resource) do
      Flicker.Providers.AshResource.facets(resource: resource, facets: facets || [])
    end
  end

  def resolve_facets(%{source: {module, _opts}}) when is_atom(module) do
    provider_facets(module)
  end

  def resolve_facets(%{source: module}) when is_atom(module) and not is_nil(module) do
    provider_facets(module)
  end

  def resolve_facets(_assigns), do: []

  defp provider_facets(module) do
    # `function_exported?/3` does not load the module, so an unloaded provider
    # would otherwise report no facets on its first render.
    if Code.ensure_loaded?(module) and function_exported?(module, :facets, 0),
      do: module.facets(),
      else: []
  end
end
