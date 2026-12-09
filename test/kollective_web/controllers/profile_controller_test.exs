defmodule KollectiveWeb.ProfileControllerTest do
  use KollectiveWeb.ConnCase, async: true

  import Kollective.AccountsFixtures

  alias Kollective.Accounts.User
  alias Kollective.Repo

  setup do
    user = user_fixture(%{username: "city_planning_test"})
    {:ok, user: user}
  end

  describe "GET /api/v1/accounts/:username_or_id/posts" do
    test "returns user posts for a valid username", %{conn: conn, user: user} do
      {:ok, post} =
        Kollective.Posts.Posts.create_post(user, %{
          "content" => "<p>City planning update</p>",
          "text" => "City planning update",
          "category" => "post",
          "target_scope" => "world",
          "visibility" => "public"
        })

      conn = get(conn, ~p"/api/v1/accounts/#{user.username}/posts?limit=20&exclude_replies=true")

      assert json = json_response(conn, 200)
      assert json["status"] == "success"
      assert is_list(json["data"])
      assert length(json["data"]) == 1
      assert hd(json["data"])["id"] == to_string(post.id)
    end

    test "returns 404 for non-existent account", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/accounts/non_existent_account_12345/posts")

      assert json = json_response(conn, 404)
      assert json["error"] == "not_found"
    end

    test "filters statuses to voice posts with type=voice and post_type=voice", %{
      conn: conn,
      user: user
    } do
      {:ok, voice_post} =
        Kollective.Posts.Posts.create_post(user, %{
          "content" => "A Voice-only broadcast",
          "text" => "A Voice-only broadcast",
          "category" => "voice",
          "target_scope" => "world",
          "visibility" => "public"
        })

      {:ok, standard_post} =
        Kollective.Posts.Posts.create_post(user, %{
          "content" => "A standard status update",
          "text" => "A standard status update",
          "category" => "post",
          "target_scope" => "world",
          "visibility" => "public"
        })

      for param <- ["type", "post_type"] do
        response =
          conn
          |> get("/api/v1/accounts/#{user.username}/statuses?#{param}=voice&limit=20")
          |> json_response(200)

        ids = Enum.map(response["data"], & &1["id"])
        assert to_string(voice_post.id) in ids
        refute to_string(standard_post.id) in ids
      end
    end
  end

  describe "GET /api/v1/profile/media/presign" do
    setup %{conn: conn, user: user} do
      authenticated_conn =
        conn
        |> put_req_header("accept", "application/json")
        |> assign(:current_user, user)
        |> assign(:current_scope, %{user: user})

      {:ok, conn: authenticated_conn}
    end

    test "generates presigned upload tickets for 'event' banner asset type", %{conn: conn} do
      params = %{
        "filename" => "summit_banner.jpg",
        "type" => "event",
        "content_type" => "image/jpeg"
      }

      response =
        conn
        |> get(~p"/api/v1/profile/media/presign", params)
        |> json_response(200)

      assert response["status"] == "success"
      assert is_binary(response["upload_url"])
      assert is_binary(response["final_asset_url"])

      expected_prefix = Kollective.Storage.prefix()
      assert response["upload_url"] =~ expected_prefix
      assert response["final_asset_url"] =~ expected_prefix
      assert response["final_asset_url"] =~ "/event/"
    end

    test "generates presigned upload tickets for 'business' profile asset type", %{conn: conn} do
      params = %{
        "filename" => "storefront.png",
        "type" => "business",
        "content_type" => "image/png"
      }

      response =
        conn
        |> get(~p"/api/v1/profile/media/presign", params)
        |> json_response(200)

      assert response["status"] == "success"
      assert is_binary(response["upload_url"])
      assert is_binary(response["final_asset_url"])

      expected_prefix = Kollective.Storage.prefix()
      assert response["upload_url"] =~ expected_prefix
      assert response["final_asset_url"] =~ expected_prefix
      assert response["final_asset_url"] =~ "/business/"
    end

    test "strictly isolates uploaded profile and event assets under test storage prefix", %{
      conn: conn
    } do
      for asset_type <- ["avatar", "banner", "event", "business"] do
        params = %{"filename" => "image.png", "type" => asset_type, "content_type" => "image/png"}

        response =
          conn
          |> get(~p"/api/v1/profile/media/presign", params)
          |> json_response(200)

        expected_prefix = Kollective.Storage.prefix()
        assert response["upload_url"] =~ expected_prefix
        assert response["final_asset_url"] =~ expected_prefix
      end
    end

    test "rejects unsupported asset type with 400 bad_request", %{conn: conn} do
      params = %{
        "filename" => "malicious.exe",
        "type" => "unsupported_type",
        "content_type" => "application/octet-stream"
      }

      response =
        conn
        |> get(~p"/api/v1/profile/media/presign", params)
        |> json_response(400)

      assert response["error"] == "Invalid asset type parameters."
    end
  end

  describe "PUT /api/v1/profile" do
    setup %{conn: conn, user: user} do
      authenticated_conn =
        conn
        |> put_req_header("accept", "application/json")
        |> assign(:current_user, user)
        |> assign(:current_scope, %{user: user})

      {:ok, conn: authenticated_conn, user: user}
    end

    test "saves editable text fields with 200 OK", %{conn: conn, user: user} do
      response =
        conn
        |> put(~p"/api/v1/profile", %{
          "user" => %{
            "display_name" => "Updated Citizen",
            "bio" => "A revised civic biography.",
            "official_website" => "https://example.com/citizen",
            "location" => "Austin, TX"
          }
        })
        |> json_response(200)

      assert response["status"] == "success"
      assert response["user"]["display_name"] == "Updated Citizen"
      assert response["user"]["bio"] == "A revised civic biography."
      assert response["user"]["location"] == "Austin, TX"

      updated = Repo.get!(User, user.id)
      assert updated.display_name == "Updated Citizen"
      assert updated.bio == "A revised civic biography."
      assert updated.official_website == "https://example.com/citizen"
      assert updated.location == "Austin, TX"
    end

    test "persists immediate avatar and banner URLs", %{conn: conn, user: user} do
      response =
        conn
        |> put(~p"/api/v1/profile", %{
          "user" => %{
            "avatar_url" => "https://cdn.example.com/avatar.jpg",
            "cover_image_url" => "https://cdn.example.com/banner.jpg"
          }
        })
        |> json_response(200)

      assert response["status"] == "success"

      updated = Repo.get!(User, user.id)
      assert updated.avatar_url.file_name == "https://cdn.example.com/avatar.jpg"
      assert updated.cover_image_url.file_name == "https://cdn.example.com/banner.jpg"
    end

    test "drops raw WKT location strings instead of persisting coordinates", %{
      conn: conn,
      user: user
    } do
      conn =
        put(conn, ~p"/api/v1/profile", %{
          "user" => %{"location" => "POINT(-97.7431 30.2672)", "bio" => "Still valid"}
        })

      assert conn.status == 200
      updated = Repo.get!(User, user.id)
      assert updated.location == nil
      assert updated.bio == "Still valid"
    end

    test "rejects inline base64 avatar payloads with 422", %{conn: conn} do
      conn =
        put(conn, ~p"/api/v1/profile", %{
          "user" => %{"avatar_url" => "data:image/png;base64,AAAA"}
        })

      assert conn.status == 422
      assert json_response(conn, 422)["status"] == "error"
    end

    test "never serializes raw WKT location strings as city/location", %{conn: conn, user: user} do
      updated =
        user
        |> Ecto.Changeset.change(%{
          location: "POINT(-97.7431 30.2672)",
          city_name: nil
        })
        |> Repo.update!()

      response =
        conn
        |> get(~p"/api/v1/accounts/#{updated.username}")
        |> json_response(200)

      data = response["data"]
      assert data["location"] == nil
      assert data["city"] == nil
      assert data["city_name"] == nil
    end

    test "returns nil avatar and banner keys when no custom media exists", %{
      conn: conn,
      user: user
    } do
      response =
        conn
        |> get(~p"/api/v1/accounts/#{user.username}")
        |> json_response(200)

      data = response["data"]
      assert data["avatar_url"] == nil
      assert data["header_url"] == nil
      assert data["cover_image_url"] == nil
      assert data["banner"] == nil
    end

    test "drops missing.png placeholder paths from avatar and banner serialization", %{
      conn: conn,
      user: user
    } do
      {:ok, updated} =
        Kollective.Accounts.Accounts.update_user_profile(user, %{
          "avatar_url" => "/avatars/original/missing.png",
          "cover_image_url" => "/headers/original/missing.png"
        })

      response =
        conn
        |> get(~p"/api/v1/accounts/#{updated.username}")
        |> json_response(200)

      data = response["data"]
      assert data["avatar_url"] == nil
      assert data["header_url"] == nil
    end
  end
end
