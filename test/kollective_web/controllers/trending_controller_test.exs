defmodule KollectiveWeb.TrendingControllerTest do
  use KollectiveWeb.ConnCase, async: false

  import Ecto.Query

  alias Kollective.Accounts.User
  alias Kollective.Hashtags.Hashtag
  alias Kollective.Repo

  setup do
    Cachex.clear(:trending_cache)
    :ok
  end

  defp create_user(country, suffix) do
    Repo.insert!(%User{
      display_name: "Trend User #{suffix}",
      username: "trend_user_#{suffix}",
      email: "trend_user_#{suffix}@example.com",
      country: country
    })
  end

  defp create_post(user, tag) do
    content = "Civic update ##{tag}"

    {:ok, post} =
      Kollective.Posts.Posts.create_post(user, %{
        "content" => content,
        "text" => content,
        "category" => "post",
        "target_scope" => "world",
        "visibility" => "public"
      })

    post
  end

  defp backdate_post(post, days) do
    inserted_at = DateTime.add(DateTime.utc_now(), -days, :day)

    Repo.update_all(
      from(p in Kollective.Posts.Post, where: p.id == ^post.id),
      set: [inserted_at: inserted_at, updated_at: inserted_at]
    )
  end

  describe "index/2 (GET /api/v1/trending/tags)" do
    test "returns trending hashtags serialized via HashtagJSON", %{conn: conn} do
      user = Kollective.Factory.insert(:user)

      conn =
        conn
        |> put_req_header("accept", "application/json")
        |> assign(:current_user, user)
        |> assign(:current_scope, %{user: user})

      %Hashtag{name: "tech"} |> Repo.insert!()

      response =
        conn
        |> get(~p"/api/v1/trending/tags")
        |> json_response(200)

      assert is_list(response["data"])
    end
  end

  describe "GET /api/v1/trends/hashtags" do
    test "ranks broad distinct voices above single-author volume", %{conn: conn} do
      author_a = create_user("US", 1)
      author_b = create_user("US", 2)
      author_c = create_user("US", 3)
      spammer = create_user("US", 4)

      # Three distinct voices on cityplanning
      create_post(author_a, "cityplanning")
      create_post(author_b, "cityplanning")
      create_post(author_c, "cityplanning")

      # One account spamming housingrights should NOT outrank it
      for _ <- 1..6, do: create_post(spammer, "housingrights")

      # A third tag keeps the local scope above the sparse-volume threshold
      create_post(author_a, "transit")

      response =
        conn
        |> get("/api/v1/trends/hashtags?country=US&limit=10")
        |> json_response(200)

      assert response["scope_country"] == "US"
      assert response["scope_country_name"] == "USA"

      tags = Enum.map(response["trends"], & &1["normalized_tag"])
      assert "cityplanning" in tags
      assert "housingrights" in tags

      assert Enum.find_index(tags, &(&1 == "cityplanning")) <
               Enum.find_index(tags, &(&1 == "housingrights"))

      city = Enum.find(response["trends"], &(&1["normalized_tag"] == "cityplanning"))
      housing = Enum.find(response["trends"], &(&1["normalized_tag"] == "housingrights"))

      assert city["unique_authors_count"] == 3
      assert city["pulses_count"] == 3
      assert housing["unique_authors_count"] == 1
      assert housing["pulses_count"] == 6
      assert city["rising_fast"] == true
    end

    test "isolates country scopes between US and IN", %{conn: conn} do
      us_authors = for i <- 1..3, do: create_user("US", "us_#{i}")
      in_authors = for i <- 1..3, do: create_user("IN", "in_#{i}")

      for {author, tag} <- Enum.with_index(us_authors, 1) do
        create_post(author, "us_civics_#{tag}")
      end

      for {author, tag} <- Enum.with_index(in_authors, 1) do
        create_post(author, "in_civics_#{tag}")
      end

      us_response =
        conn
        |> get("/api/v1/trends/hashtags?country=USA&limit=10")
        |> json_response(200)

      in_response =
        conn
        |> get("/api/v1/trends/hashtags?country=India&limit=10")
        |> json_response(200)

      us_tags = Enum.map(us_response["trends"], & &1["normalized_tag"])
      in_tags = Enum.map(in_response["trends"], & &1["normalized_tag"])

      assert us_response["scope_country"] == "US"
      assert in_response["scope_country"] == "IN"

      assert Enum.any?(us_tags, &String.starts_with?(&1, "us_civics_"))
      refute Enum.any?(us_tags, &String.starts_with?(&1, "in_civics_"))

      assert Enum.any?(in_tags, &String.starts_with?(&1, "in_civics_"))
      refute Enum.any?(in_tags, &String.starts_with?(&1, "us_civics_"))
    end

    test "falls back to global scope when a country has fewer than three active tags", %{
      conn: conn
    } do
      us_authors = for i <- 1..3, do: create_user("US", "fallback_#{i}")

      for {author, tag} <- Enum.with_index(us_authors, 1) do
        create_post(author, "national_#{tag}")
      end

      # Canada has no posts of its own yet.
      response =
        conn
        |> get("/api/v1/trends/hashtags?country=CA&limit=10")
        |> json_response(200)

      assert response["scope_country"] == "GLOBAL"
      assert response["scope_country_name"] == "GLOBAL"

      assert Enum.any?(
               response["trends"],
               &String.starts_with?(&1["normalized_tag"], "national_")
             )
    end

    test "widens to the 14 day window when the 72 hour window is sparse", %{conn: conn} do
      authors = for i <- 1..3, do: create_user("MX", "wide_#{i}")

      for {author, tag} <- Enum.with_index(authors, 1) do
        author |> create_post("mexico_civic_#{tag}") |> backdate_post(5)
      end

      response =
        conn
        |> get("/api/v1/trends/hashtags?country=MX&limit=10")
        |> json_response(200)

      assert response["scope_country"] == "MX"

      tags = Enum.map(response["trends"], & &1["normalized_tag"])
      assert Enum.any?(tags, &String.starts_with?(&1, "mexico_civic_"))
    end

    test "uses the Cloudflare edge header for logged-out visitors", %{conn: conn} do
      authors = for i <- 1..3, do: create_user("IN", "edge_#{i}")

      for {author, tag} <- Enum.with_index(authors, 1) do
        create_post(author, "edge_issue_#{tag}")
      end

      response =
        conn
        |> put_req_header("cf-ipcountry", "India")
        |> get("/api/v1/trends/hashtags?limit=10")
        |> json_response(200)

      assert response["scope_country"] == "IN"

      assert Enum.any?(
               response["trends"],
               &String.starts_with?(&1["normalized_tag"], "edge_issue_")
             )
    end

    test "lets an authenticated member explicitly switch to global scope", %{conn: conn} do
      us_authors = for i <- 1..3, do: create_user("US", "toggle_us_#{i}")
      in_authors = for i <- 1..3, do: create_user("IN", "toggle_in_#{i}")

      for {author, tag} <- Enum.with_index(us_authors, 1) do
        create_post(author, "toggle_us_tag_#{tag}")
      end

      for {author, tag} <- Enum.with_index(in_authors, 1) do
        create_post(author, "toggle_in_tag_#{tag}")
      end

      response =
        conn
        |> assign(:current_user, hd(us_authors))
        |> get("/api/v1/trends/hashtags?country=global&limit=10")
        |> json_response(200)

      assert response["scope_country"] == "GLOBAL"

      tags = Enum.map(response["trends"], & &1["normalized_tag"])
      assert Enum.any?(tags, &String.starts_with?(&1, "toggle_in_tag_"))
    end

    test "honors the requested limit for the sidebar widget", %{conn: conn} do
      authors = for i <- 1..3, do: create_user("US", "limit_#{i}")

      for {author, tag} <- Enum.with_index(authors, 1) do
        create_post(author, "limit_tag_#{tag}")
      end

      response =
        conn
        |> get("/api/v1/trends/hashtags?country=US&limit=2")
        |> json_response(200)

      assert length(response["trends"]) == 2
    end
  end
end
