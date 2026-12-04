if Code.ensure_loaded?(Ash) do
  defmodule Flicker.SearchableConfigVerifierTest do
    use ExUnit.Case, async: false

    import ExUnit.CaptureIO

    alias Flicker.Searchable.Verifiers.Config

    @moduletag :ash

    defp verify(searchable, extra \\ nil, attributes \\ nil) do
      name = Module.concat(__MODULE__, "Fixture#{System.unique_integer([:positive])}")

      attributes =
        attributes ||
          quote do
            uuid_primary_key(:id)
            attribute(:title, :string, public?: true)
            attribute(:org_id, :uuid, public?: true)
          end

      capture_io(:stderr, fn ->
        Code.compile_quoted(
          quote do
            defmodule unquote(name) do
              use Ash.Resource, domain: nil, data_layer: Ash.DataLayer.Ets, extensions: [Flicker.Searchable]

              attributes do
                unquote(attributes)
              end

              relationships do
                belongs_to(:owner, Flicker.Test.Tenancy.Org, source_attribute: :org_id, define_attribute?: false)
              end

              actions do
                defaults([:read, :destroy])

                read :search do
                  argument(:query, :string, allow_nil?: true)
                end

                read :find do
                  argument(:text, :string, allow_nil?: true)
                end
              end

              unquote(extra)

              searchable do
                unquote(searchable)
              end
            end
          end
        )
      end)

      Config.verify(name.spark_dsl_config())
    end

    defp message(searchable, extra \\ nil, attributes \\ nil) do
      assert {:error, %Spark.Error.DslError{message: message}} = verify(searchable, extra, attributes)
      message
    end

    test "accepts a block whose names all exist" do
      assert :ok =
               verify(
                 quote do
                   label(:title)
                   match([:title])
                   search_action(:search)
                   scope(:org, :org_id)
                   scope(:owner, [:owner, :name])
                 end
               )
    end

    test "rejects an unknown search_action or read_action" do
      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     search_action(:nope)
                   )
               )
             ) =~ "search_action :nope is not an action"

      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     read_action(:nope)
                   )
               )
             ) =~ "read_action :nope is not an action"
    end

    test "rejects a search_action or read_action that is not a read" do
      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     read_action(:destroy)
                   )
               )
             ) =~ "is a destroy action, not a read action"
    end

    test "rejects search_action and read_action together" do
      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     search_action(:search)
                     read_action(:read)
                   )
               )
             ) =~
               "either search_action or read_action"
    end

    test "rejects a search_action without the query argument, and accepts query_argument" do
      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     search_action(:find)
                   )
               )
             ) =~ "takes no :query argument"

      assert :ok =
               verify(
                 quote(
                   do:
                     (
                       label(:title)
                       search_action(:find)
                       query_argument(:text)
                     )
                 )
               )
    end

    test "rejects match, label, and sublabel fields the resource lacks" do
      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     match([:titel])
                   )
               )
             ) =~ "match names :titel"

      assert message(quote(do: label(:name))) =~ "label names :name"

      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     sublabel(:state)
                   )
               )
             ) =~ "sublabel names :state"

      assert :ok = verify(quote(do: label(fn record -> record.title end)))
    end

    test "rejects a scope with neither or both of a path and an argument" do
      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     scope(:org)
                   )
               )
             ) =~ "scope :org needs a path or an argument"

      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     search_action(:search)
                     scope(:org, :org_id, argument: :query)
                   )
               )
             ) =~
               "scope :org sets both a path and an argument"
    end

    test "rejects a scope path that does not end in an attribute" do
      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     scope(:org, :organisation_id)
                   )
               )
             ) =~
               "ends in :organisation_id, which is not an attribute"

      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     scope(:org, [:company, :id])
                   )
               )
             ) =~
               "crosses :company, which is not a relationship"

      assert message(
               quote(
                 do:
                   (
                     label(:title)
                     scope(:org, [:owner, :title])
                   )
               )
             ) =~
               "ends in :title, which is not an attribute"
    end

    test "rejects a composite primary key" do
      attributes =
        quote do
          attribute(:a, :string, primary_key?: true, allow_nil?: false, public?: true)
          attribute(:b, :string, primary_key?: true, allow_nil?: false, public?: true)
          attribute(:title, :string, public?: true)
          attribute(:org_id, :uuid, public?: true)
        end

      assert message(quote(do: label(:title)), nil, attributes) =~ "needs a single-field primary key"
    end
  end
end
