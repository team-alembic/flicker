if Code.ensure_loaded?(Ash) do
  defmodule Flicker.SearchableEdgesTest do
    use ExUnit.Case, async: false

    import ExUnit.CaptureLog

    alias Flicker.Query
    alias Flicker.Searchable.{Info, Provider}
    alias Flicker.Test.{SearchEdges, SearchKinds, Tenancy}

    @moduletag :ash

    setup do
      suffix = System.unique_integer([:positive])
      acme = Tenancy.org!("Acme #{suffix}")
      globex = Tenancy.org!("Globex #{suffix}")
      %{acme: acme, globex: globex, word: "w#{suffix}"}
    end

    defp actor(orgs), do: %{org_ids: Enum.map(orgs, & &1.id)}

    defp edge_search(text, opts) do
      {:ok, results} = SearchEdges.Search.search(Query.parse(text, SearchEdges.Search.facets()), opts)
      results
    end

    defp tenancy_search(text, opts) do
      {:ok, results} = Tenancy.Search.search(Query.parse(text, Tenancy.Search.facets()), opts)
      results
    end

    defp labels(results), do: Enum.map(results, & &1.label)

    describe "a pinned tenant" do
      test "a typed org: value for another tenant finds nothing, even with no policy", ctx do
        SearchEdges.memo!(ctx.acme, "Acme #{ctx.word}")
        SearchEdges.memo!(ctx.globex, "Globex #{ctx.word}")

        results =
          capture_log_result(fn -> edge_search("org:#{ctx.globex.id} #{ctx.word}", tenant: ctx.acme.id) end)

        assert labels(results) == []
      end

      test "keeps a tenant-less search inside the pinned tenant", ctx do
        SearchEdges.memo!(ctx.acme, "Acme #{ctx.word}")
        SearchEdges.memo!(ctx.globex, "Globex #{ctx.word}")

        assert ctx.word |> edge_search(tenant: ctx.acme.id) |> labels() == ["Acme #{ctx.word}"]
        assert "org:#{ctx.acme.id} #{ctx.word}" |> edge_search(tenant: ctx.acme.id) |> labels() == ["Acme #{ctx.word}"]
      end

      test "a tenant-enforcing resource reads only the pinned tenant", ctx do
        Tenancy.task!(ctx.acme, "#{ctx.word}-acme")
        Tenancy.task!(ctx.globex, "#{ctx.word}-globex")
        both = actor([ctx.acme, ctx.globex])

        assert "org:#{ctx.globex.id} #{ctx.word}" |> tenancy_search(actor: both, tenant: ctx.acme.id) |> labels() ==
                 []
      end
    end

    describe "typed scope values" do
      test "a value naming no record matches nothing, rather than widening the search", ctx do
        SearchEdges.memo!(ctx.acme, "Acme #{ctx.word}")
        missing = Ash.UUID.generate()

        assert "org:#{missing} #{ctx.word}" |> edge_search([]) |> labels() == []
      end

      test "a malformed value logs at debug, not as a warning", ctx do
        log = capture_log([level: :warning], fn -> edge_search("org:zzz #{ctx.word}", []) end)
        refute log =~ "left out"
      end

      test "are capped at :scope_value_limit per scope", ctx do
        orgs = for n <- 1..4, do: Tenancy.org!("Org #{n} #{ctx.word}")
        text = Enum.map_join(orgs, " ", &"org:#{&1.id}") <> " x"
        query = Query.parse(text, Tenancy.Search.facets())

        jobs = Tenancy.Search.plan(query, Keyword.put(plan_opts(), :scope_value_limit, 2))

        assert jobs |> Enum.filter(&(&1.resource == Tenancy.Task)) |> length() == 2
      end
    end

    describe "a failing read" do
      test "a resource whose match raises is left out and named in the log", ctx do
        SearchEdges.memo!(ctx.acme, "Acme #{ctx.word}")

        log =
          capture_log([level: :warning], fn ->
            assert ctx.word |> edge_search(timeout: 2_000) |> labels() == ["Acme #{ctx.word}"]
          end)

        assert log =~ "left out Flicker.Test.SearchEdges.Boom: boom"
      end

      test "a resource that times out is left out and named in the log", ctx do
        SearchEdges.memo!(ctx.acme, "Acme #{ctx.word}")

        log =
          capture_log([level: :warning], fn ->
            assert ctx.word |> edge_search(timeout: 100) |> labels() == ["Acme #{ctx.word}"]
          end)

        assert log =~ "left out Flicker.Test.SearchEdges.Slow: timed out"
      end
    end

    describe "several reads of one resource" do
      test "share the group limit across tenants instead of filling it from the first", ctx do
        for org <- [ctx.acme, ctx.globex], n <- 1..6, do: Tenancy.task!(org, "#{ctx.word}-#{org.name}-#{n}")

        labels =
          "org:#{ctx.acme.id} org:#{ctx.globex.id} #{ctx.word}"
          |> tenancy_search(actor: actor([ctx.acme, ctx.globex]))
          |> labels()

        assert length(labels) == 5
        assert Enum.any?(labels, &(&1 =~ ctx.acme.name))
        assert Enum.any?(labels, &(&1 =~ ctx.globex.name))
      end

      test "share the group limit across argument values", ctx do
        shop = Tenancy.app!(ctx.acme, "Shop")
        blog = Tenancy.app!(ctx.acme, "Blog")
        for app <- [shop, blog], n <- 1..6, do: Tenancy.case!(app, "#{app.name} #{ctx.word} #{n}")

        labels =
          "app:#{shop.id} app:#{blog.id} #{ctx.word}"
          |> tenancy_search(actor: actor([ctx.acme]))
          |> labels()

        assert length(labels) == 5
        assert Enum.any?(labels, &String.starts_with?(&1, "Shop"))
        assert Enum.any?(labels, &String.starts_with?(&1, "Blog"))
      end
    end

    describe "fetch/2" do
      test "resolves a tenant-enforcing result as its tenant", ctx do
        Tenancy.task!(ctx.acme, "#{ctx.word}-task")
        [result] = tenancy_search("org:#{ctx.acme.id} #{ctx.word}", actor: actor([ctx.acme]))

        assert result.value =~ ~r/\Atask:#{ctx.acme.id}:/
        assert {:ok, [fetched]} = Tenancy.Search.fetch([result.value], actor: actor([ctx.acme]))
        assert fetched.label == "#{ctx.word}-task"
      end

      test "refuses a value from a tenant other than the pinned one", ctx do
        Tenancy.task!(ctx.globex, "#{ctx.word}-task")
        [result] = tenancy_search("org:#{ctx.globex.id} #{ctx.word}", actor: actor([ctx.globex]))

        assert {:ok, []} =
                 Tenancy.Search.fetch([result.value], actor: actor([ctx.acme, ctx.globex]), tenant: ctx.acme.id)
      end

      test "resolves a result found through an argument scope", ctx do
        shop = Tenancy.app!(ctx.acme, "Shop")
        Tenancy.case!(shop, "Case #{ctx.word}")
        [result] = tenancy_search("app:#{shop.id} #{ctx.word}", actor: actor([ctx.acme]))

        assert {:ok, [fetched]} = Tenancy.Search.fetch([result.value], actor: actor([ctx.acme]))
        assert fetched.label == "Case #{ctx.word}"
      end

      test "ignores an unknown kind or a malformed value" do
        assert {:ok, []} = Tenancy.Search.fetch(["nope:1", "task", "task:no-tenant"], actor: actor([]))
      end
    end

    describe "kind" do
      test "two resources with the same short name and no kind raise, naming the kind" do
        assert_raise ArgumentError, ~r/share the kind "account"/, fn ->
          Provider.search(Query.parse("x", []), domains: [SearchKinds], actor: nil)
        end

        assert_raise ArgumentError, ~r/share the kind "account"/, fn ->
          Provider.fetch(["account:1"], domains: [SearchKinds], actor: nil)
        end
      end

      test "a kind option keeps result values apart" do
        account = Ash.create!(SearchKinds.Admin.Account, %{name: "Root"}, authorize?: false)
        opts = [resources: [SearchKinds.Billing.Account, SearchKinds.Admin.Account], actor: nil]

        {:ok, [result]} = Provider.search(Query.parse("Root", []), opts)
        assert result.value == "admin_account:#{account.id}"
        assert {:ok, [%{label: "Root"}]} = Provider.fetch([result.value], opts)
      end
    end

    describe "provider options" do
      test "an unknown :present key fails at compile time" do
        assert_raise ArgumentError, ~r/unknown key in :present .*\[:iconn\]/, fn ->
          Code.compile_quoted(
            quote do
              defmodule Flicker.SearchableEdgesTest.BadPresent do
                use Flicker.Searchable.Provider,
                  domains: [Flicker.Test.SearchEdges],
                  present: [{Flicker.Test.SearchEdges.Memo, iconn: "x"}]
              end
            end
          )
        end
      end

      test "an unknown top-level option fails at compile time" do
        assert_raise ArgumentError, ~r/unknown option: \[:group_limt\]/, fn ->
          Code.compile_quoted(
            quote do
              defmodule Flicker.SearchableEdgesTest.BadOption do
                use Flicker.Searchable.Provider, domains: [Flicker.Test.SearchEdges], group_limt: 3
              end
            end
          )
        end
      end

      test "scopes built by a function call are accepted, and checked with their values" do
        Code.compile_quoted(
          quote do
            defmodule Flicker.SearchableEdgesTest.CalledScopes do
              use Flicker.Searchable.Provider,
                domains: [Flicker.Test.SearchEdges],
                scopes: Flicker.SearchableEdgesTest.scopes(:label),
                group_limit: 5
            end
          end
        )

        assert [%{key: :org}] = Flicker.SearchableEdgesTest.CalledScopes.facets()

        assert_raise ArgumentError, ~r/unknown option in scope :org: \[:lable\]/, fn ->
          Code.compile_quoted(
            quote do
              defmodule Flicker.SearchableEdgesTest.BadCalledScopes do
                use Flicker.Searchable.Provider,
                  domains: [Flicker.Test.SearchEdges],
                  scopes: Flicker.SearchableEdgesTest.scopes(:lable)
              end
            end
          )
        end
      end

      test "rank/3 receives the provider's options" do
        assert [] == Provider.rank([], Query.parse("", []), group_limit: 1)
      end
    end

    test "group headings pluralise the short name" do
      assert Info.pluralise("Category") == "Categories"
      assert Info.pluralise("Box") == "Boxes"
      assert Info.pluralise("Match") == "Matches"
      assert Info.pluralise("Day") == "Days"
      assert Info.pluralise("Album") == "Albums"
    end

    def scopes(label_key), do: [org: [{label_key, "Org"}, resource: Tenancy.Org, search: [:name], option_label: :name]]

    defp plan_opts, do: [domains: [Tenancy], scopes: [org: [resource: Tenancy.Org, option_label: :name]], actor: nil]

    defp capture_log_result(fun) do
      parent = self()
      capture_log(fn -> send(parent, {:result, fun.()}) end)
      assert_received {:result, result}
      result
    end
  end
end
