# lib/kollective_web/controllers/posts/trending_controller.ex
defmodule KollectiveWeb.TrendingController do
  use KollectiveWeb, :controller
  alias Kollective.Hashtags.Hashtags
  alias Kollective.Trending.Trends
  alias KollectiveWeb.HashtagJSON

  # GET /api/v1/trending/tags
  def index(conn, _params) do
    tags = Hashtags.list_trending_tags(10)

    conn
    |> put_status(:ok)
    |> json(HashtagJSON.trending(tags))
  end

  # GET /api/v1/trends/hashtags?limit=4&country=USA
  #
  # Country resolution priority:
  #   1. authenticated user's saved country
  #   2. explicit ?country= query param
  #   3. Cloudflare CF-IPCountry edge header (logged-out visitors)
  #   4. global fallback (handled inside Trends when local volume is sparse)
  def hashtags(conn, params) do
    user =
      conn.assigns[:current_user] ||
        (conn.assigns[:current_scope] && conn.assigns.current_scope.user)

    explicit_country = params["country"]

    country =
      cond do
        explicit_global?(explicit_country) ->
          nil

        user && user.country ->
          user.country

        explicit_country not in [nil, ""] ->
          explicit_country

        true ->
          edge_country(conn)
      end

    result =
      Trends.list_trending_hashtags(
        country: country,
        limit: params["limit"]
      )

    conn
    |> put_status(:ok)
    |> json(%{
      trends: result.trends,
      scope_country: result.scope_country,
      scope_country_name: result.scope_country_name
    })
  end

  defp explicit_global?(value) when is_binary(value) do
    String.downcase(String.trim(value)) in ["global", "world", "all"]
  end

  defp explicit_global?(_), do: false

  defp edge_country(conn) do
    conn
    |> get_req_header("cf-ipcountry")
    |> List.first()
    |> case do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end
end
