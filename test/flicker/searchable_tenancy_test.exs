if Code.ensure_loaded?(Ash) do
  defmodule Flicker.SearchableTenancyTest do
    # `compile/1` captures stderr, which all processes share. Async tests start
    # while other test files still compile, so their warnings would be captured too.
    use ExUnit.Case, async: false

    import ExUnit.CaptureIO

    alias Flicker.Query
    alias Flicker.Searchable.Provider
    alias Flicker.Test.Tenancy
    alias Flicker.Test.Tenancy.{Note, Search, Task}

    @moduletag :ash

    setup do
      suffix = System.unique_integer([:positive])
      acme = Tenancy.org!("Acme #{suffix}")
      globex = Tenancy.org!("Globex #{suffix}")
      %{acme: acme, globex: globex, word: "w#{suffix}"}
    end

    defp search(text, actor, opts \\ []) do
      {:ok, results} = Search.search(Query.parse(text, Search.facets()), [actor: actor] ++ opts)
      results
    end

    defp actor(orgs), do: %{org_ids: Enum.map(orgs, & &1.id)}

    defp titles(results), do: Enum.map(results, & &1.label)

    describe "a tenant-less search action (L1 search_action)" do
      test "searches every organisation the actor belongs to, and no other", ctx do
        Tenancy.note!(ctx.acme, "Acme #{ctx.word}")
        Tenancy.note!(ctx.globex, "Globex #{ctx.word}")

        assert ctx.word |> search(actor([ctx.acme, ctx.globex])) |> titles() |> Enum.sort() ==
                 ["Acme #{ctx.word}", "Globex #{ctx.word}"]

        assert ctx.word |> search(actor([ctx.acme])) |> titles() == ["Acme #{ctx.word}"]
      end

      test "an org: pill narrows it with one read, and cannot widen it", ctx do
        Tenancy.note!(ctx.acme, "Acme #{ctx.word}")
        Tenancy.note!(ctx.globex, "Globex #{ctx.word}")
        both = actor([ctx.acme, ctx.globex])

        assert "org:#{ctx.globex.id} #{ctx.word}" |> search(both) |> titles() == ["Globex #{ctx.word}"]
        assert "org:#{ctx.globex.id} #{ctx.word}" |> search(actor([ctx.acme])) == []

        query = Query.parse("org:#{ctx.acme.id} org:#{ctx.globex.id} x", Search.facets())

        jobs =
          Provider.plan(query,
            domains: [Tenancy],
            scopes: [org: [resource: Tenancy.Org, option_label: :name]],
            actor: %{org_ids: []}
          )

        assert [%{tenant: nil}] = Enum.filter(jobs, &(&1.resource == Note))
      end

      test "a reference reads the action with no text and ranks the record first", ctx do
        Tenancy.note!(ctx.acme, "Unrelated #{ctx.word}", 42)

        assert [%{meta: %{exact: true}} = note] = search("N-42", actor([ctx.acme]))
        assert note.meta.href == "/notes/#{note.meta.record.id}"
      end
    end

    describe "a tenant-enforcing action" do
      test "is skipped when no org: pill gives it a tenant", ctx do
        Tenancy.task!(ctx.acme, "#{ctx.word}-1")

        refute ctx.word |> search(actor([ctx.acme])) |> Enum.any?(&(&1.group == "Tasks"))
      end

      test "reads once per org: value, as that tenant", ctx do
        Tenancy.task!(ctx.acme, "#{ctx.word}-acme")
        Tenancy.task!(ctx.globex, "#{ctx.word}-globex")
        both = actor([ctx.acme, ctx.globex])
        text = "org:#{ctx.acme.id} org:#{ctx.globex.id} #{ctx.word}"

        tasks = text |> search(both) |> Enum.filter(&(&1.group == "Tasks")) |> titles() |> Enum.sort()
        assert tasks == ["#{ctx.word}-acme", "#{ctx.word}-globex"]

        jobs =
          Provider.plan(Query.parse(text, Search.facets()),
            domains: [Tenancy],
            scopes: [org: [resource: Tenancy.Org, option_label: :name]],
            actor: %{org_ids: []}
          )

        assert jobs |> Enum.filter(&(&1.resource == Task)) |> Enum.map(& &1.tenant) |> Enum.sort() ==
                 Enum.sort([ctx.acme.id, ctx.globex.id])
      end

      test "the policy still refuses a pinned tenant the actor is not in", ctx do
        Tenancy.task!(ctx.globex, "#{ctx.word}-globex")

        assert "org:#{ctx.globex.id} #{ctx.word}" |> search(actor([ctx.acme])) == []
      end

      test "a search module (L1 search) applies its own match", ctx do
        Tenancy.task!(ctx.acme, "#{ctx.word}-match")
        Tenancy.task!(ctx.acme, "x-#{ctx.word}")

        assert "org:#{ctx.acme.id} #{ctx.word}" |> search(actor([ctx.acme])) |> titles() == ["#{ctx.word}-match"]
      end
    end

    describe "an argument scope" do
      test "leaves the resource out while its required argument has no value", ctx do
        app = Tenancy.app!(ctx.acme, "Shop")
        Tenancy.case!(app, "Case #{ctx.word}")

        refute ctx.word |> search(actor([ctx.acme])) |> Enum.any?(&(&1.group == "Cases"))
      end

      test "passes each app: value to the action in its own read", ctx do
        shop = Tenancy.app!(ctx.acme, "Shop")
        admin = Tenancy.app!(ctx.acme, "Admin")
        blog = Tenancy.app!(ctx.acme, "Blog")
        Tenancy.case!(shop, "Shop #{ctx.word}")
        Tenancy.case!(admin, "Admin #{ctx.word}")
        Tenancy.case!(blog, "Blog #{ctx.word}")

        assert "app:#{shop.id} #{ctx.word}" |> search(actor([ctx.acme])) |> titles() == ["Shop #{ctx.word}"]

        assert "app:#{shop.id} app:#{admin.id} #{ctx.word}" |> search(actor([ctx.acme])) |> titles() |> Enum.sort() ==
                 ["Admin #{ctx.word}", "Shop #{ctx.word}"]
      end

      test "leaves resources without the scope out, as a path scope does", ctx do
        shop = Tenancy.app!(ctx.acme, "Shop")
        Tenancy.note!(ctx.acme, "Note #{ctx.word}")
        Tenancy.case!(shop, "Case #{ctx.word}")

        assert "app:#{shop.id} #{ctx.word}" |> search(actor([ctx.acme])) |> Enum.map(& &1.group) == ["Cases"]
      end
    end

    describe "the tenancy verifier" do
      defp compile(body) do
        name = Module.concat(__MODULE__, "Fixture#{System.unique_integer([:positive])}")

        capture_io(:stderr, fn ->
          Code.compile_quoted(
            quote do
              defmodule unquote(name) do
                use Ash.Resource, domain: nil, data_layer: Ash.DataLayer.Ets, extensions: [Flicker.Searchable]

                multitenancy do
                  strategy(:attribute)
                  attribute(:org_id)
                end

                attributes do
                  uuid_primary_key(:id)
                  attribute(:org_id, :uuid, allow_nil?: false)
                end

                unquote(body)
              end
            end
          )
        end)
      end

      test "warns about a tenant-enforcing resource with no tenant scope" do
        output =
          compile(
            quote do
              actions do
                defaults([:read])
              end

              searchable do
                label(:id)
              end
            end
          )

        assert output =~ "requires a tenant and no scope maps to :org_id"
      end

      test "warns about a tenant-less resource with no tenant scope" do
        output =
          compile(
            quote do
              actions do
                read :read do
                  primary?(true)
                  multitenancy(:bypass_all)
                end
              end

              searchable do
                label(:id)
              end
            end
          )

        assert output =~ "an `org:` facet leaves it out"
      end

      test "is quiet when a scope maps to the multitenancy attribute" do
        output =
          compile(
            quote do
              actions do
                defaults([:read])
              end

              searchable do
                label(:id)
                scope(:org, :org_id)
              end
            end
          )

        assert output == ""
      end

      test "rejects an argument scope the search action does not take" do
        name = Module.concat(__MODULE__, "Arg#{System.unique_integer([:positive])}")

        capture_io(:stderr, fn ->
          Code.compile_quoted(
            quote do
              defmodule unquote(name) do
                use Ash.Resource, domain: nil, data_layer: Ash.DataLayer.Ets, extensions: [Flicker.Searchable]

                attributes do
                  uuid_primary_key(:id)
                end

                actions do
                  defaults([:read])
                end

                searchable do
                  label(:id)
                  scope(:app, argument: :app_id)
                end
              end
            end
          )
        end)

        assert {:error, %Spark.Error.DslError{message: message}} =
                 Flicker.Searchable.Verifiers.Config.verify(name.spark_dsl_config())

        assert message =~ "names :app_id, which the search action does not take"
      end

      test "rejects search_action and search together" do
        name = Module.concat(__MODULE__, "Both#{System.unique_integer([:positive])}")

        capture_io(:stderr, fn ->
          Code.compile_quoted(
            quote do
              defmodule unquote(name) do
                use Ash.Resource, domain: nil, data_layer: Ash.DataLayer.Ets, extensions: [Flicker.Searchable]

                attributes do
                  uuid_primary_key(:id)
                end

                actions do
                  defaults([:read])
                end

                searchable do
                  label(:id)
                  search_action(:read)
                  search(Flicker.Test.Tenancy.CodePrefix)
                end
              end
            end
          )
        end)

        assert {:error, %Spark.Error.DslError{message: message}} =
                 Flicker.Searchable.Verifiers.Config.verify(name.spark_dsl_config())

        assert message =~ "either search_action or search"
      end
    end
  end
end
