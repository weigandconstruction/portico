defmodule Portico.Spec.Resolver do
  @moduledoc """
  Resolves $ref references in OpenAPI specifications.

  This module handles JSON Pointer resolution for $ref objects, replacing them
  with the actual referenced content from within the same document.

  ## Examples

      # Before resolution:
      %{"$ref" => "#/components/parameters/Query"}

      # After resolution (assuming Query parameter exists):
      %{"in" => "query", "name" => "query", "schema" => %{"type" => "string"}}

  """

  @doc """
  Resolves all $ref references in an OpenAPI specification.

  Takes a parsed OpenAPI spec (as a map) and returns the same spec
  with all $ref objects replaced by their referenced content.

  ## Parameters

  - `spec` - The parsed OpenAPI specification as a map

  ## Returns

  The same specification with all $ref references resolved.

  Every use of a ref shares one resolved term, so the result can be far
  larger once flattened (by `inspect/2`, `Jason.encode!/2`, or sending it to
  another process) than it is in memory.

  ## Examples

      spec = %{
        "paths" => %{
          "/users" => %{
            "parameters" => [%{"$ref" => "#/components/parameters/Query"}]
          }
        },
        "components" => %{
          "parameters" => %{
            "Query" => %{"in" => "query", "name" => "q"}
          }
        }
      }

      resolved = Portico.Spec.Resolver.resolve(spec)
      # resolved["paths"]["/users"]["parameters"] will contain the actual Query parameter

  """
  def resolve(spec) when is_map(spec) do
    targets = collect_targets(spec, spec, %{})
    {resolved, _cache} = resolve_refs(spec, targets, MapSet.new(), {spec, targets}, %{})
    resolved
  end

  # Expands each ref target once and reuses that term everywhere it's
  # referenced, so a spec whose refs fan out (every level a big map pointing
  # at the next) stays linear in time and memory. The cache is passed through
  # the walk instead of living in ETS, which copies terms and so would undo
  # the sharing.
  #
  # `visiting` holds the targets being expanded and the targets enclosing
  # them. A ref to one of those closes a cycle and is left in place. Results
  # with such a ref are cached too, so where a cycle gets cut depends on
  # which ref was resolved first; caching per cycle context instead is
  # exponential for densely connected schemas.
  #
  # `targets` is this node's place in a tree of the keys leading to every ref
  # target (nil when no ref points at or below it). Inside a ref's expansion,
  # walking into another target reuses it rather than expanding it again.
  defp resolve_refs(%{"$ref" => ref} = current, _targets, visiting, context, cache) do
    case follow_ref(ref, context, cache, MapSet.new()) do
      {{target, targets, enclosing}, cache} ->
        key = targets.ref

        cond do
          MapSet.member?(visiting, key) ->
            {current, cache}

          Map.has_key?(cache, key) ->
            {Map.fetch!(cache, key), cache}

          true ->
            expand(target, targets, MapSet.union(visiting, enclosing), context, cache)
        end

      # Refs that only point at each other
      {:loop, cache} ->
        {current, cache}
    end
  end

  defp resolve_refs(current, targets, visiting, context, cache) when is_map(current) do
    {pairs, cache} =
      Enum.map_reduce(current, cache, fn {key, value}, cache ->
        {value, cache} =
          case targets[key] do
            %{ref: _} = value_targets ->
              resolve_target(value, value_targets, visiting, context, cache)

            value_targets ->
              resolve_refs(value, value_targets, visiting, context, cache)
          end

        {{key, value}, cache}
      end)

    {Map.new(pairs), cache}
  end

  defp resolve_refs(current, _targets, visiting, context, cache) when is_list(current) do
    Enum.map_reduce(current, cache, &resolve_refs(&1, nil, visiting, context, &2))
  end

  defp resolve_refs(current, _targets, _visiting, _context, cache), do: {current, cache}

  # A target reached by walking into it. One that is itself a ref resolves
  # like that ref, so it's never cached as a ref left in place in a cycle.
  defp resolve_target(%{"$ref" => _} = target, _targets, visiting, context, cache),
    do: resolve_refs(target, nil, visiting, context, cache)

  defp resolve_target(target, %{ref: ref} = targets, visiting, context, cache) do
    cond do
      # Outside any ref's expansion (the walk from the root) nothing is being
      # visited, so the target resolves as fully as it can. That result
      # replaces one expanded inside a cycle, for the refs that come later.
      MapSet.size(visiting) == 0 ->
        {resolved, cache} = resolve_refs(target, targets, visiting, context, cache)
        {resolved, Map.put(cache, ref, resolved)}

      Map.has_key?(cache, ref) ->
        {Map.fetch!(cache, ref), cache}

      true ->
        expand(target, targets, visiting, context, cache)
    end
  end

  defp expand(target, %{ref: ref} = targets, visiting, context, cache) do
    {resolved, cache} = resolve_refs(target, targets, MapSet.put(visiting, ref), context, cache)
    {resolved, Map.put(cache, ref, resolved)}
  end

  # Follows a ref through targets that are refs themselves to the first one
  # that isn't, or to :loop when they only point at each other
  defp follow_ref(ref, context, cache, seen) do
    cond do
      Map.has_key?(cache, {:follow, ref}) ->
        {Map.fetch!(cache, {:follow, ref}), cache}

      MapSet.member?(seen, ref) ->
        {:loop, cache}

      true ->
        {found, cache} =
          case resolve_json_pointer(ref, context) do
            {%{"$ref" => next}, _targets, _enclosing} ->
              follow_ref(next, context, cache, MapSet.put(seen, ref))

            found ->
              {found, cache}
          end

        {found, Map.put(cache, {:follow, ref}, found)}
    end
  end

  # Builds the tree of keys leading to every ref target, with the ref under
  # :ref at the target itself
  defp collect_targets(current, root, targets) when is_map(current) do
    targets =
      with %{"$ref" => "#/" <> pointer = ref} <- current,
           {:ok, targets} <- put_target(targets, root, pointer, ref) do
        targets
      else
        _ -> targets
      end

    current |> Map.values() |> collect_targets(root, targets)
  end

  defp collect_targets(current, root, targets) when is_list(current),
    do: Enum.reduce(current, targets, &collect_targets(&1, root, &2))

  defp collect_targets(_current, _root, targets), do: targets

  # Takes one segment at a time and gives up at the first that isn't in the
  # spec, so a long pointer to nowhere (say in example data) costs nothing.
  # Such a ref still raises if the walk ever reaches it.
  defp put_target(targets, node, pointer, ref) do
    [segment | rest] = :binary.split(pointer, "/")
    segment = unescape(segment)
    child_targets = Map.get(targets, segment, %{})

    with %{^segment => child} <- node,
         {:ok, child_targets} <- put_child_target(child_targets, child, rest, ref) do
      {:ok, Map.put(targets, segment, child_targets)}
    else
      _ -> :error
    end
  end

  defp put_child_target(targets, _node, [], ref), do: {:ok, Map.put_new(targets, :ref, ref)}
  defp put_child_target(targets, node, [rest], ref), do: put_target(targets, node, rest, ref)

  # Resolves a JSON Pointer reference like "#/components/parameters/Query" to
  # the target, its place in the targets tree, and the targets enclosing it
  # (those whose expansion contains it, so not ones above a $ref, which
  # expands to something else)
  defp resolve_json_pointer("#/" <> pointer, {root, targets}) do
    pointer
    |> String.split("/")
    |> Enum.reduce({root, targets, MapSet.new()}, fn segment, {acc, acc_targets, enclosing} ->
      segment = unescape(segment)

      enclosing =
        case {acc, acc_targets} do
          {%{"$ref" => _}, _} -> MapSet.new()
          {_, %{ref: enclosing_ref}} -> MapSet.put(enclosing, enclosing_ref)
          _ -> enclosing
        end

      case acc do
        %{^segment => value} -> {value, acc_targets[segment], enclosing}
        _ -> raise "Reference not found: #/#{pointer}"
      end
    end)
  end

  defp resolve_json_pointer(ref, _context) do
    raise "Unsupported reference format: #{ref}. Only internal references starting with '#/' are supported."
  end

  # Handle escaped characters in JSON Pointer
  defp unescape(segment), do: String.replace(segment, "~1", "/") |> String.replace("~0", "~")
end
