# test/kollective_web/controllers/hashtag_controller_test.exs
defmodule KollectiveWeb.HashtagControllerTest do
  use KollectiveWeb.ConnCase, async: true
  import Kollective.Factory

  setup %{conn: conn} do
    user = insert(:user)

    authenticated_conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign(:current_user, user)
      |> assign(:current_scope, %{user: user})

    {:ok, conn: authenticated_conn, user: user}
  end

  describe "show/2 (GET /api/v1/timelines/tag/:tag)" do
    test "returns a successfully serialized timeline of posts for a valid hashtag", %{
      conn: conn,
      user: user
    } do
      post = insert_tagged_post!(user, "Testing #elixir rules!", "elixir")

      response =
        conn
        |> get(~p"/api/v1/timelines/tag/elixir")
        |> json_response(200)

      assert response["status"] == "success"
      assert response["tag"] == "elixir"
      assert is_list(response["data"])
      assert to_string(post.id) in Enum.map(response["data"], & &1["id"])
    end
  end

  describe "show_by_query/2 (GET /api/discovery/hashtag)" do
    test "extracts tag parameter from URL query string and strips whitespace gracefully", %{
      conn: conn
    } do
      response =
        conn
        |> get(~p"/api/v1/discovery/hashtag", %{"tag" => "  PHOENIX  "})
        |> json_response(200)

      assert response["status"] == "success"
      assert response["tag"] == "phoenix"
      assert is_list(response["data"])
    end

    test "falls back to 400 bad_request guard block when tag query parameter is missing", %{
      conn: conn
    } do
      response =
        conn
        |> get(~p"/api/v1/discovery/hashtag", %{"malformed_key" => "value"})
        |> json_response(400)

      assert response["status"] == "error"
      assert response["code"] == "missing_tag_parameter"
      assert response["message"] =~ "You must provide a valid 'tag' parameter"
    end
  end

  describe "GET /api/v1/hashtags/:tag" do
    test "matches hashtags case-insensitively and excludes unrelated posts", %{
      conn: conn,
      user: user
    } do
      upper = insert_tagged_post!(user, "Town hall notes #CityPlanning", "cityplanning")
      lower = insert_tagged_post!(user, "More #cityplanning updates", "cityplanning")
      unrelated = insert_tagged_post!(user, "Parks budget #GreenGrid", "greengrid")

      response =
        conn
        |> get(~p"/api/v1/hashtags/CityPlanning")
        |> json_response(200)

      assert response["status"] == "success"
      assert response["tag"] == "cityplanning"

      ids = Enum.map(response["data"], & &1["id"])
      assert to_string(upper.id) in ids
      assert to_string(lower.id) in ids
      refute to_string(unrelated.id) in ids

      assert response["post_count"] == 2
      assert response["has_more"] == false
      assert response["next_cursor"] == nil
    end

    test "paginates distinct pages in descending order and terminates cleanly", %{
      conn: conn,
      user: user
    } do
      created =
        for index <- 1..3 do
          insert_tagged_post!(user, "Co-op note #{index} #coop", "coop")
        end

      all_ids = created |> Enum.map(&to_string(&1.id)) |> Enum.sort(:desc)

      page1 =
        conn
        |> get(~p"/api/v1/hashtags/coop", %{"limit" => "2"})
        |> json_response(200)

      page1_ids = Enum.map(page1["data"], & &1["id"])

      assert page1["has_more"] == true
      assert page1_ids == Enum.take(all_ids, 2)
      assert page1["next_cursor"] == List.last(page1_ids)

      page2 =
        conn
        |> get(~p"/api/v1/hashtags/coop", %{
          "limit" => "2",
          "cursor" => page1["next_cursor"]
        })
        |> json_response(200)

      page2_ids = Enum.map(page2["data"], & &1["id"])

      assert page2["has_more"] == false
      assert page2["next_cursor"] == nil
      assert page1_ids ++ page2_ids == all_ids
      assert page1["post_count"] == 3
    end

    test "strips a leading # from the route tag and accepts the all scope", %{
      conn: conn,
      user: user
    } do
      _post = insert_tagged_post!(user, "Local note #Civics", "civics")

      response =
        conn
        |> get("/api/v1/hashtags/%23Civics", %{"scope" => "all"})
        |> json_response(200)

      assert response["tag"] == "civics"
      assert length(response["data"]) == 1
    end
  end

  describe "follow/2 and unfollow/2 (POST /api/v1/tags/:tag/follow and unfollow)" do
    test "successfully follows and unfollows a hashtag by tag name", %{conn: conn} do
      follow_res =
        conn
        |> post(~p"/api/v1/tags/elixir/follow")
        |> json_response(200)

      assert follow_res["name"] == "elixir"
      assert follow_res["following"] == true

      tags_res =
        conn
        |> get(~p"/api/v1/followed_tags")
        |> json_response(200)

      assert Enum.any?(tags_res, fn t -> t["name"] == "elixir" end)

      unfollow_res =
        conn
        |> post(~p"/api/v1/tags/elixir/unfollow")
        |> json_response(200)

      assert unfollow_res["name"] == "elixir"
      assert unfollow_res["following"] == false
    end
  end

  # ExMachina inserts bypass the Post changeset pipeline, so tag associations
  # must be linked explicitly for hashtag timeline tests.
  defp insert_tagged_post!(user, content, tag_name) do
    post = insert(:post, author: user, content: content)
    hashtag = Kollective.Posts.Posts.get_or_create_hashtag(tag_name)

    {:ok, post_id} = Ecto.ULID.dump(post.id)
    {:ok, hashtag_id} = Ecto.ULID.dump(hashtag.id)

    Kollective.Repo.insert_all("posts_hashtags", [
      %{post_id: post_id, hashtag_id: hashtag_id}
    ])

    post
  end
end
