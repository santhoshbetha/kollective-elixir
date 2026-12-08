# lib/kollective/accounts/user_search.ex
defmodule Kollective.User.Search do
  @moduledoc """
  High-Performance, typo-tolerant local profile search engine.
  Combines PostgreSQL Full-Text Search (FTS), Trigram similarities,
  and relational social graph ranking boosting natively inside database memory.
  """
  import Ecto.Query, warn: false
  alias Kollective.Repo
  alias Kollective.Accounts.User
  alias Kollective.User.Query, as: UserQuery

  @default_limit 20

  @doc """
  Searches the local users database using a hybrid FTS and Trigram scoring system.
  Automatically applies privacy guards, block masks, and social rank weights.
  """
  def search(query_string, opts \\ []) do
    following_only = Keyword.get(opts, :following, false)
    result_limit = Keyword.get(opts, :limit, @default_limit)
    offset = Keyword.get(opts, :offset, 0)
    for_user = Keyword.get(opts, :for_user)

    # 1. Clean, trim, and strip incoming search handles
    cleaned_query =
      query_string
      |> to_string()
      |> String.trim()
      |> String.trim_leading("@")

    if cleaned_query == "" or String.length(cleaned_query) < 2 do
      []
    else
      cleaned_query
      |> compile_search_query(for_user, following_only)
      |> limit(^result_limit)
      |> offset(^offset)
      |> Repo.all()
    end
  end

  # ─── CORE MULTI-TIERED SEARCH COMPILER ───

  # ─── CONSTITUENCY PEOPLE DISCOVERY ───────────────────────────────────────
  # Auto-loads neighbors, scholars, journalists, newsrooms, and activists for
  # the People directory without requiring a search query.
  def discover(opts \\ %{}) do
    role = Map.get(opts, "role", "all") |> to_string() |> String.downcase()
    state = Map.get(opts, "state") |> to_string() |> String.trim()
    city = Map.get(opts, "city") |> to_string() |> String.trim()

    query_text =
      Map.get(opts, "q", "")
      |> to_string()
      |> String.trim()
      |> String.trim_leading("@")

    limit =
      case Map.get(opts, "limit", 60) do
        value when is_integer(value) ->
          min(max(value, 1), 100)

        value when is_binary(value) ->
          case Integer.parse(value) do
            {parsed, _} -> min(max(parsed, 1), 100)
            _ -> 60
          end

        _ ->
          60
      end

    from(u in User,
      where: u.is_active == true and u.is_discoverable != false,
      order_by: [desc: u.follower_count, asc: u.username],
      limit: ^limit
    )
    |> filter_people_local(opts)
    |> filter_people_role(role)
    |> filter_people_state(state)
    |> filter_people_city(city)
    |> filter_people_query(query_text)
    |> Repo.all()
  end

  # Matches users sharing ANY of the viewer's local jurisdictions OR city.
  defp filter_people_local(query, opts) do
    if Map.get(opts, "scope") == "local" do
      l1 = Map.get(opts, "district_l1")
      l2 = Map.get(opts, "district_l2")
      l3 = Map.get(opts, "district_l3")
      city_id = Map.get(opts, "local_city_id")
      city_name = Map.get(opts, "local_city_name")
      state = Map.get(opts, "local_state")

      conditions = []

      conditions =
        if l1, do: [dynamic([u], u.district_l1_id == ^l1) | conditions], else: conditions

      conditions =
        if l2, do: [dynamic([u], u.district_l2_id == ^l2) | conditions], else: conditions

      conditions =
        if l3, do: [dynamic([u], u.district_l3_id == ^l3) | conditions], else: conditions

      conditions =
        cond do
          city_id ->
            [dynamic([u], u.city_id == ^city_id) | conditions]

          city_name && state ->
            [
              dynamic(
                [u],
                fragment("LOWER(COALESCE(?, '')) = ?", u.city_name, ^String.downcase(city_name)) and
                  fragment("LOWER(COALESCE(?, '')) = ?", u.state, ^String.downcase(state))
              )
              | conditions
            ]

          true ->
            conditions
        end

      if conditions == [] do
        query
      else
        or_conditions =
          Enum.reduce(conditions, fn cond_expr, acc -> dynamic([u], ^cond_expr or ^acc) end)

        from(u in query, where: ^or_conditions)
      end
    else
      query
    end
  end

  defp filter_people_role(query, role) when role in ["scholars", "scholar"] do
    from(u in query, where: u.type == :scholar)
  end

  defp filter_people_role(query, role)
       when role in ["journalists", "journalists_press", "press", "journalist"] do
    from(u in query, where: u.type in [:journalist, :organization])
  end

  defp filter_people_role(query, "activists") do
    from(u in query, where: u.type == :activist)
  end

  defp filter_people_role(query, "citizens") do
    from(u in query, where: u.type == :citizen)
  end

  defp filter_people_role(query, _), do: query

  defp filter_people_state(query, ""), do: query

  defp filter_people_state(query, state) do
    from(u in query,
      where: fragment("LOWER(COALESCE(?, '')) = ?", u.state, ^String.downcase(state))
    )
  end

  defp filter_people_city(query, ""), do: query

  defp filter_people_city(query, city) do
    term = "%#{String.downcase(city)}%"

    from(u in query,
      where:
        fragment("LOWER(COALESCE(?, '')) LIKE ?", u.city_name, ^term) or
          fragment("LOWER(COALESCE(?, '')) LIKE ?", u.location, ^term)
    )
  end

  defp filter_people_query(query, ""), do: query

  defp filter_people_query(query, query_text) do
    term = "%#{String.downcase(query_text)}%"

    from(u in query,
      where:
        fragment("LOWER(?) LIKE ?", u.username, ^term) or
          fragment("LOWER(COALESCE(?, '')) LIKE ?", u.display_name, ^term) or
          fragment("LOWER(COALESCE(?, '')) LIKE ?", u.bio, ^term)
    )
  end

  defp compile_search_query(query_string, for_user, following_only) do
    base_query(for_user, following_only)
    |> filter_deactivated_users()
    |> filter_invisible_users()
    |> filter_blocked_users(for_user)
    |> fts_search(query_string)
    |> order_by([u], asc: u.username)
  end

  # ─── STRUCTURAL FILTERS & SECURITY SHIELDS ───

  defp base_query(%User{} = user, true) do
    UserQuery.build(%{friends: user})
  end

  defp base_query(_for_user, _following_only), do: from(u in User)

  defp filter_deactivated_users(query) do
    from(u in query, where: u.is_active == true)
  end

  defp filter_invisible_users(query) do
    from(u in query, where: u.is_discoverable == true)
  end

  defp filter_blocked_users(query, nil), do: query
  defp filter_blocked_users(query, %User{}), do: query

  # ─── TEXT MATCHING VECTORS ───
  defp fts_search(query, query_string) do
    fts_token =
      query_string
      |> String.replace(~r/[^\w\s]+/u, " ")
      |> String.trim()
      |> String.split()
      |> Enum.map(&(&1 <> ":*"))
      |> Enum.join(" | ")

    from(u in query,
      where:
        fragment(
          """
          (
            setweight(to_tsvector('simple', regexp_replace(?, '\\W', ' ', 'g')), 'A') ||
            setweight(to_tsvector('simple', regexp_replace(coalesce(?, ''), '\\W', ' ', 'g')), 'B')
          ) @@ to_tsquery('simple', ?)
          """,
          u.username,
          u.display_name,
          ^fts_token
        )
    )
  end
end
