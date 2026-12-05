if Code.ensure_loaded?(Ash) and Code.ensure_loaded?(Spark.Dsl.Extension) do
  defmodule Flicker.Searchable.Verifiers.Config do
    @moduledoc """
    Rejects a `searchable` block that names actions, fields, or scope paths the
    resource does not have.

    It checks that `search_action` and `read_action` name read actions and are
    not both set, that `search_action` takes its `query_argument` and is not set
    with `search`, that `match`, `label`, and `sublabel` name fields, that each
    `scope` sets one of a path or an argument the action takes, that a path ends
    in an attribute, and that the primary key is a single field.
    """

    use Spark.Dsl.Verifier

    alias Flicker.Searchable.Scope
    alias Spark.Dsl.Verifier

    @impl true
    def verify(dsl) do
      resource = Verifier.get_persisted(dsl, :module)

      [
        &verify_primary_key/1,
        &verify_actions/1,
        &verify_fields/1,
        &verify_scopes/1
      ]
      |> Enum.find_value(:ok, fn check ->
        case check.(dsl) do
          :ok -> nil
          {:error, message} -> error(resource, message)
        end
      end)
    end

    defp verify_primary_key(dsl) do
      case Ash.Resource.Info.primary_key(dsl) do
        [_one] ->
          :ok

        keys ->
          {:error, "needs a single-field primary key, and this resource's is #{inspect(keys)}"}
      end
    end

    defp verify_actions(dsl) do
      search_action = option(dsl, :search_action)
      read_action = option(dsl, :read_action)

      cond do
        search_action && option(dsl, :search) ->
          {:error, "set either search_action or search, not both"}

        search_action && read_action ->
          {:error, "set either search_action or read_action, not both"}

        error = read_action_error(dsl, :search_action, search_action) ->
          error

        error = read_action_error(dsl, :read_action, read_action) ->
          error

        search_action ->
          query_argument_error(dsl, search_action)

        true ->
          :ok
      end
    end

    defp read_action_error(_dsl, _option, nil), do: nil

    defp read_action_error(dsl, option, name) do
      case Ash.Resource.Info.action(dsl, name) do
        %{type: :read} ->
          nil

        nil ->
          {:error, "#{option} #{inspect(name)} is not an action of this resource"}

        %{type: type} ->
          {:error, "#{option} #{inspect(name)} is a #{type} action, not a read action"}
      end
    end

    defp query_argument_error(dsl, search_action) do
      argument = option(dsl, :query_argument) || :query
      action = Ash.Resource.Info.action(dsl, search_action)

      if Enum.any?(action.arguments, &(&1.name == argument)),
        do: :ok,
        else:
          {:error,
           "search_action #{inspect(search_action)} takes no #{inspect(argument)} argument for the typed text. " <>
             "Add `argument #{inspect(argument)}, :string, allow_nil?: true`, or set query_argument."}
    end

    defp verify_fields(dsl) do
      named =
        Enum.map(option(dsl, :match) || [], &{:match, &1}) ++
          for key <- [:label, :sublabel], name = option(dsl, key), is_atom(name), do: {key, name}

      case Enum.find(named, fn {_option, name} -> is_nil(Ash.Resource.Info.field(dsl, name)) end) do
        nil ->
          :ok

        {option, name} ->
          {:error, "#{option} names #{inspect(name)}, which is not a field of this resource"}
      end
    end

    defp verify_scopes(dsl) do
      arguments =
        case search_action(dsl) do
          nil -> []
          action -> Enum.map(action.arguments, & &1.name)
        end

      dsl
      |> Verifier.get_entities([:searchable])
      |> Enum.filter(&match?(%Scope{}, &1))
      |> Enum.find_value(:ok, &scope_error(&1, arguments, dsl))
    end

    defp scope_error(%Scope{key: key, path: nil, argument: nil}, _arguments, _dsl),
      do: {:error, "scope #{inspect(key)} needs a path or an argument"}

    defp scope_error(%Scope{key: key, path: path, argument: argument}, _arguments, _dsl)
         when not is_nil(path) and not is_nil(argument),
         do: {:error, "scope #{inspect(key)} sets both a path and an argument"}

    defp scope_error(%Scope{key: key, argument: argument}, arguments, _dsl) when not is_nil(argument) do
      if argument not in arguments,
        do: {:error, "scope #{inspect(key)} names #{inspect(argument)}, which the search action does not take"}
    end

    defp scope_error(%Scope{key: key, path: path}, _arguments, dsl) do
      case path_error(dsl, path) do
        nil -> nil
        message -> {:error, "scope #{inspect(key)} path #{inspect(path)} #{message}"}
      end
    end

    defp path_error(resource, [attribute]) do
      if !Ash.Resource.Info.attribute(resource, attribute),
        do: "ends in #{inspect(attribute)}, which is not an attribute"
    end

    defp path_error(resource, [relationship | rest]) do
      case Ash.Resource.Info.relationship(resource, relationship) do
        nil ->
          "crosses #{inspect(relationship)}, which is not a relationship"

        %{destination: destination} ->
          if Code.ensure_loaded?(destination), do: path_error(destination, rest)
      end
    end

    defp search_action(dsl) do
      name = option(dsl, :search_action) || option(dsl, :read_action)

      if name,
        do: Ash.Resource.Info.action(dsl, name),
        else: Ash.Resource.Info.primary_action(dsl, :read)
    end

    defp option(dsl, key), do: Verifier.get_option(dsl, [:searchable], key)

    defp error(resource, message),
      do: {:error, Spark.Error.DslError.exception(module: resource, path: [:searchable], message: message)}
  end
end
