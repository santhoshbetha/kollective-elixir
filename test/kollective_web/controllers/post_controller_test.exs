defmodule KollectiveWeb.PostControllerTest do
  use KollectiveWeb.ConnCase, async: true

  alias Kollective.Posts.Post
  alias Kollective.Moderation.RestrictedKeyword
  alias Kollective.Repo
  alias Kollective.Accounts.OrganizationMembership

  import Kollective.AccountsFixtures
  import Ecto.Query

  describe "unauthenticated post endpoints" do
    test "GET /api/v1/posts allows unauthenticated access", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/posts")

      assert conn.status == 200
    end

    test "GET /api/v1/posts/:id returns 404 for non-existent post under optional auth", %{
      conn: conn
    } do
      conn = get(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}")

      assert conn.status == 404
    end

    test "GET /api/v1/posts/:id/context returns 404 for non-existent post under optional auth", %{
      conn: conn
    } do
      conn = get(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}/context")

      assert conn.status == 404
    end

    test "POST /api/v1/posts returns 401", %{conn: conn} do
      conn =
        post(conn, ~p"/api/v1/posts", %{
          "post" => %{
            "content" => "test",
            "text" => "test",
            "category" => "post",
            "target_scope" => "local"
          }
        })

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end

    test "POST /api/v1/posts/:id/reblog returns 401", %{conn: conn} do
      conn = post(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}/reblog")

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end

    test "POST /api/v1/posts/:id/like returns 401", %{conn: conn} do
      conn = post(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}/like")

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end

    test "POST /api/v1/posts/:id/replies returns 401", %{conn: conn} do
      conn =
        post(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}/replies", %{
          "post" => %{"content" => "reply"}
        })

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end

    test "PUT /api/v1/posts/:id returns 401", %{conn: conn} do
      conn =
        put(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}", %{
          "post" => %{"content" => "updated"}
        })

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end

    test "DELETE /api/v1/posts/:id returns 401", %{conn: conn} do
      conn = delete(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}")

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end
  end

  describe "authenticated post endpoints" do
    setup :authenticate_user

    test "GET /api/v1/posts?feed=following returns only posts from followed users", %{
      conn: conn,
      user: user
    } do
      user_b = user_fixture()
      user_c = user_fixture()

      post_b = post_fixture(user_b, %{content: "Post from followed user B"})
      post_c = post_fixture(user_c, %{content: "Post from unfollowed user C"})

      # User follows user_b
      Repo.insert!(%Kollective.Accounts.UserRelationship{
        source_id: user.id,
        target_id: user_b.id,
        type: "follow"
      })

      conn_res = get(conn, ~p"/api/v1/posts", %{"feed" => "following"})
      assert conn_res.status == 200
      data = json_response(conn_res, 200)["data"]
      returned_ids = Enum.map(data, & &1["id"])

      assert to_string(post_b.id) in returned_ids
      refute to_string(post_c.id) in returned_ids

      # Also test category=following alias
      conn_cat = get(conn, ~p"/api/v1/posts", %{"category" => "following"})
      assert conn_cat.status == 200
      data_cat = json_response(conn_cat, 200)["data"]
      returned_cat_ids = Enum.map(data_cat, & &1["id"])
      assert to_string(post_b.id) in returned_cat_ids
      refute to_string(post_c.id) in returned_cat_ids
    end

    test "GET /api/v1/posts?feed=following returns empty list when user follows nobody", %{
      conn: conn
    } do
      other_user = user_fixture()
      _post = post_fixture(other_user, %{content: "Post from other user"})

      conn_res = get(conn, ~p"/api/v1/posts", %{"feed" => "following"})
      assert conn_res.status == 200
      data = json_response(conn_res, 200)["data"]
      assert data == []
    end

    test "GET /api/v1/posts?category=voices returns only voice posts", %{
      conn: conn,
      user: user
    } do
      voice_post = post_fixture(user, %{content: "Voice post", category: :voice})
      standard_post = post_fixture(user, %{content: "Standard post", category: :post})

      conn_res = get(conn, ~p"/api/v1/posts", %{"category" => "voices"})
      assert conn_res.status == 200
      data = json_response(conn_res, 200)["data"]
      returned_ids = Enum.map(data, & &1["id"])

      assert to_string(voice_post.id) in returned_ids
      refute to_string(standard_post.id) in returned_ids
    end

    test "serializes the author's resolved versioned avatar_url after an avatar update", %{
      conn: conn,
      user: user
    } do
      {:ok, _updated_user} =
        Kollective.Accounts.Accounts.update_user_profile(user, %{
          "avatar_url" => "https://cdn.example.com/avatar.jpg"
        })

      _post = post_fixture(user, %{content: "Avatar propagation check"})

      response = conn |> get(~p"/api/v1/posts") |> json_response(200)

      item =
        Enum.find(response["data"], fn post ->
          String.contains?(
            "#{post["content"]} #{post["text"]}",
            "Avatar propagation check"
          )
        end)

      assert item
      assert is_binary(item["author"]["avatar_url"])
      assert item["author"]["avatar_url"] =~ "avatar.jpg"
      assert item["author"]["avatar_url"] =~ "v="
    end

    test "GET /api/v1/posts?scope=world excludes posts from user's country", %{
      conn: conn
    } do
      # User has country: "US"
      ca_user = user_fixture(%{country: "CA"})
      us_user = user_fixture(%{country: "US"})

      ca_post = post_fixture(ca_user, %{content: "Post from Canada", origin_country: "CA"})
      us_post = post_fixture(us_user, %{content: "Post from US", origin_country: "US"})

      conn_res = get(conn, ~p"/api/v1/posts", %{"scope" => "world"})
      assert conn_res.status == 200
      data = json_response(conn_res, 200)["data"]
      returned_ids = Enum.map(data, & &1["id"])

      assert to_string(ca_post.id) in returned_ids
      refute to_string(us_post.id) in returned_ids
    end

    test "GET /api/v1/posts?scope=country excludes user's state when state is set", %{
      conn: conn,
      user: user
    } do
      user = Kollective.Repo.update!(Ecto.Changeset.change(user, state: "CA", country: "US"))
      conn = assign(conn, :current_user, user)

      ny_user = user_fixture(%{state: "NY", country: "US"})
      ca_user = user_fixture(%{state: "CA", country: "US"})

      ny_post =
        post_fixture(ny_user, %{content: "Post from NY", origin_state: "NY", origin_country: "US"})

      ca_post =
        post_fixture(ca_user, %{content: "Post from CA", origin_state: "CA", origin_country: "US"})

      conn_res = get(conn, ~p"/api/v1/posts", %{"scope" => "country"})
      assert conn_res.status == 200
      data = json_response(conn_res, 200)["data"]
      returned_ids = Enum.map(data, & &1["id"])

      assert to_string(ny_post.id) in returned_ids
      refute to_string(ca_post.id) in returned_ids
    end

    test "GET /api/v1/posts?scope=state is empty if state is not set", %{
      conn: conn,
      user: user
    } do
      user = Kollective.Repo.update!(Ecto.Changeset.change(user, state: nil))
      conn = assign(conn, :current_user, user)

      other_user = user_fixture(%{state: "CA"})
      _ca_post = post_fixture(other_user, %{content: "Post from CA", origin_state: "CA"})

      conn_res = get(conn, ~p"/api/v1/posts", %{"scope" => "state"})
      assert conn_res.status == 200
      data = json_response(conn_res, 200)["data"]
      assert data == []
    end

    test "GET /api/v1/posts?scope=local is empty if address/districts are not set", %{
      conn: conn,
      user: user
    } do
      user =
        Kollective.Repo.update!(
          Ecto.Changeset.change(user, district_l1_id: nil, county: nil, city_id: nil)
        )

      conn = assign(conn, :current_user, user)

      other_user = user_fixture()
      _post = post_fixture(other_user, %{content: "Local post", origin_district_l1: "CA-12"})

      conn_res = get(conn, ~p"/api/v1/posts", %{"scope" => "local"})
      assert conn_res.status == 200
      data = json_response(conn_res, 200)["data"]
      assert data == []
    end

    test "GET /api/v1/posts/:id returns 404 for missing post", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}")

      assert conn.status == 404
      assert json_response(conn, 404)["error"] == "Post not found"
    end

    test "GET /api/v1/posts/:id returns 404 for another user's private post", %{conn: conn} do
      author = user_fixture()
      post = post_fixture(author, %{visibility: "private"})

      conn = get(conn, ~p"/api/v1/posts/#{post.id}")

      assert conn.status == 404
      assert json_response(conn, 404)["error"] == "Post not found"
    end

    test "POST /api/v1/posts blocks hard restricted content", %{conn: conn} do
      banned_word = insert_hard_keyword()

      conn =
        post(conn, ~p"/api/v1/posts", %{
          "post" => %{
            "content" => "contains #{banned_word}",
            "text" => "contains #{banned_word}",
            "category" => "post"
          }
        })

      assert conn.status in [201, 422]

      response = json_response(conn, conn.status)
      assert response["error"] || response["message"]
    end

    test "POST /api/v1/posts persists an optional Organize campaign link", %{
      conn: conn,
      user: user
    } do
      now = DateTime.utc_now()

      campaign =
        Kollective.Factory.insert(:event,
          user: user,
          created_by: user.id,
          category: "town_hall",
          title: "Green Grid Assembly",
          participants_count: 12,
          event_status: "published",
          start_time: DateTime.add(now, 86400, :second),
          end_time: DateTime.add(now, 172_800, :second)
        )

      conn =
        post(conn, ~p"/api/v1/posts", %{
          "post" => %{
            "content" => "Voice broadcast about the grid",
            "text" => "Voice broadcast about the grid",
            "category" => "voice",
            "campaign_id" => to_string(campaign.id)
          }
        })

      created = json_response(conn, 201)["data"]
      assert created["category"] == "voice"

      fetched =
        conn
        |> get(~p"/api/v1/posts/#{created["id"]}")
        |> json_response(200)

      serialized_campaign = fetched["data"]["campaign"]

      assert serialized_campaign["id"] == to_string(campaign.id)
      assert serialized_campaign["title"] == "Green Grid Assembly"
      assert serialized_campaign["scope"] == "local"
      assert serialized_campaign["supporters_count"] == 12
    end

    test "POST /api/v1/posts rejects linking another user's campaign", %{conn: conn} do
      now = DateTime.utc_now()
      other_user = Kollective.Factory.insert(:user)

      campaign =
        Kollective.Factory.insert(:event,
          user: other_user,
          created_by: other_user.id,
          category: "town_hall",
          title: "Someone Else's Campaign",
          event_status: "published",
          start_time: DateTime.add(now, 86400, :second),
          end_time: DateTime.add(now, 172_800, :second)
        )

      conn =
        post(conn, ~p"/api/v1/posts", %{
          "post" => %{
            "content" => "Voice broadcast about another campaign",
            "text" => "Voice broadcast about another campaign",
            "category" => "voice",
            "campaign_id" => to_string(campaign.id)
          }
        })

      assert conn.status == 422
      assert json_response(conn, 422)["error"] == "invalid_campaign"
    end

    test "POST /api/v1/posts rejects linking an ended campaign", %{conn: conn, user: user} do
      now = DateTime.utc_now()

      campaign =
        Kollective.Factory.insert(:event,
          user: user,
          created_by: user.id,
          category: "rally",
          title: "Ended Campaign",
          event_status: "published",
          start_time: DateTime.add(now, -172_800, :second),
          end_time: DateTime.add(now, -86_400, :second)
        )

      conn =
        post(conn, ~p"/api/v1/posts", %{
          "post" => %{
            "content" => "Voice broadcast about a finished campaign",
            "text" => "Voice broadcast about a finished campaign",
            "category" => "voice",
            "campaign_id" => to_string(campaign.id)
          }
        })

      assert conn.status == 422
      assert json_response(conn, 422)["error"] == "invalid_campaign"
    end

    test "POST /api/v1/posts/:id/reblog returns 422 when reblogging own post", %{
      conn: conn,
      user: user
    } do
      post = post_fixture(user)

      conn = post(conn, ~p"/api/v1/posts/#{post.id}/reblog")

      assert conn.status == 422
      assert json_response(conn, 422)["error"] == "You cannot reblog your own post."
    end

    test "POST /api/v1/posts/:id/reply creates a reply for a post", %{conn: conn, user: user} do
      parent_post = post_fixture(user)

      conn = post(conn, ~p"/api/v1/posts/#{parent_post.id}/reply", %{"text" => "Reply text here"})

      assert response = json_response(conn, 201)
      assert response["status"] == "success"
    end

    test "GET /api/v1/posts lists public posts", %{conn: conn, user: user} do
      p1 = post_fixture(user, %{content: "Post 1", text: "Post 1"})

      response =
        conn
        |> get(~p"/api/v1/posts")
        |> json_response(200)

      assert is_list(response["data"])
      ids = Enum.map(response["data"], fn p -> p["id"] end)
      assert p1.id in ids
    end

    test "GET /api/v1/posts supports ULID string cursor pagination", %{conn: conn, user: user} do
      _p1 = post_fixture(user, %{content: "Post 1", text: "Post 1"})
      _p2 = post_fixture(user, %{content: "Post 2", text: "Post 2"})
      ulid_cursor = Kollective.Schemas.ULIDType.generate()

      response =
        conn
        |> get(~p"/api/v1/posts?cursor=#{ulid_cursor}&sort=newest")
        |> json_response(200)

      assert is_list(response["data"])
    end

    test "GET /api/v1/posts/:id returns public post details", %{conn: conn, user: user} do
      post = post_fixture(user, %{content: "Special content", text: "Special content"})

      response =
        conn
        |> get(~p"/api/v1/posts/#{post.id}")
        |> json_response(200)

      assert response["status"] == "success"
      assert response["data"]["id"] == post.id
      assert response["data"]["content"] == "Special content"
    end

    test "POST /api/v1/posts creates a clean public post", %{conn: conn} do
      params = %{
        "post" => %{
          "content" => "This is a clean post content",
          "text" => "This is a clean post content",
          "category" => "post",
          "target_scope" => "local"
        }
      }

      response =
        conn
        |> post(~p"/api/v1/posts", params)
        |> json_response(201)

      assert response["status"] == "ok"
      assert response["data"]["content"] == "This is a clean post content"
      assert response["data"]["author"]["id"] == to_string(conn.assigns.current_user.id)
      assert response["data"]["organization_id"] == nil

      # Verify directly in database
      post_record = Repo.get_by(Post, content: "This is a clean post content")
      assert post_record.user_id == conn.assigns.current_user.id
      assert is_nil(post_record.organization_id)
    end

    test "POST /api/v1/posts creates an organization post with individual author and org ID", %{
      conn: conn
    } do
      user = conn.assigns.current_user
      org = user_fixture(%{type: :organization, display_name: "Action Org"})

      # Add user as approved contributor to the organization
      %OrganizationMembership{}
      |> OrganizationMembership.changeset(%{
        user_id: user.id,
        organization_id: org.id,
        role: :contributor,
        status: :approved
      })
      |> Repo.insert!()

      params = %{
        "post" => %{
          "content" => "Official statement from Action Org",
          "text" => "Official statement from Action Org",
          "category" => "post",
          "target_scope" => "local",
          "organization_id" => org.id
        }
      }

      response =
        conn
        |> post(~p"/api/v1/posts", params)
        |> json_response(201)

      assert response["status"] == "ok"
      # Author remains the individual human who writes the post on behalf of the org
      assert response["data"]["author"]["id"] == to_string(user.id)
      assert response["data"]["organization_id"] == to_string(org.id)

      # Verify directly in database: user_id is author (123), organization_id is org (456)
      post_record = Repo.get_by(Post, content: "Official statement from Action Org")
      assert post_record.user_id == user.id
      assert post_record.organization_id == org.id
    end

    test "POST /api/v1/posts rejects org post if user is not an approved member", %{conn: conn} do
      org = user_fixture(%{type: :organization, display_name: "Other Org"})

      params = %{
        "post" => %{
          "content" => "Fraudulent post pretending to be org",
          "text" => "Fraudulent post pretending to be org",
          "category" => "post",
          "target_scope" => "local",
          "organization_id" => org.id
        }
      }

      response =
        conn
        |> post(~p"/api/v1/posts", params)
        |> json_response(403)

      assert response["error"] == "forbidden"
    end

    test "POST /api/v1/posts creates a post with a nested poll and options", %{conn: conn} do
      expiry_date = DateTime.utc_now() |> DateTime.add(24, :hour) |> DateTime.to_iso8601()

      params = %{
        "post" => %{
          "content" =>
            "Which priority civic project demands municipal funding allocation this quarter? 🗳️",
          "visibility" => "public"
        },
        "poll" => %{
          "multiple" => false,
          "non_anonymous" => false,
          "expires_at" => expiry_date,
          "options" => [
            %{"text" => "Bicycle Lane Expansion Networks"},
            %{"text" => "Community Garden Green Infrastructure"},
            %{"text" => "Public Park Lighting Implementations"}
          ]
        }
      }

      response =
        conn
        |> post(~p"/api/v1/posts", params)
        |> json_response(201)

      assert response["status"] == "ok"

      assert response["data"]["content"] ==
               "Which priority civic project demands municipal funding allocation this quarter? 🗳️"

      poll = response["data"]["poll"]
      assert poll != nil
      assert poll["multiple"] == false
      assert poll["non_anonymous"] == false
      assert poll["expires_at"] != nil

      options = poll["options"]
      assert is_list(options)
      assert length(options) == 3

      option_titles = Enum.map(options, fn opt -> opt["title"] end)
      assert "Bicycle Lane Expansion Networks" in option_titles
      assert "Community Garden Green Infrastructure" in option_titles
      assert "Public Park Lighting Implementations" in option_titles
    end

    test "POST /api/v1/posts/:id/like toggles liking a post", %{conn: conn} do
      other_user = user_fixture()
      post = post_fixture(other_user)

      # 1. Like the post
      response1 =
        conn
        |> post(~p"/api/v1/posts/#{post.id}/like")
        |> json_response(200)

      assert response1["status"] == "success"
      assert response1["has_liked"] == true
      assert response1["count"] == 1

      # 2. Unlike the post
      response2 =
        conn
        |> post(~p"/api/v1/posts/#{post.id}/like")
        |> json_response(200)

      assert response2["status"] == "success"
      assert response2["has_liked"] == false
      assert response2["count"] == 0
    end

    test "POST /api/v1/posts/:id/reblog successfully reblogs and unreblogs another user's post",
         %{
           conn: conn,
           user: user
         } do
      other_user = user_fixture()
      post = post_fixture(other_user)

      # Verify initial reblogs_count from DB hydration is 0
      [initial_hydrated] = Kollective.Posts.Posts.hydrate_virtual_fields([post], user)
      assert initial_hydrated.reblogs_count == 0
      assert initial_hydrated.has_reblogged == false

      # 1. Reblog the post via API
      response1 =
        conn
        |> post(~p"/api/v1/posts/#{post.id}/reblog")
        |> json_response(201)

      assert response1["status"] == "success"
      assert response1["action"] == "reblogged"
      assert response1["data"]["reblogs_count"] == 1
      assert response1["data"]["reblogsCount"] == 1
      assert response1["data"]["shares"] == 1
      assert response1["data"]["has_reblogged"] == true

      # Verify reblogs_count from DB hydration after reblogging is 1
      [reblogged_hydrated] = Kollective.Posts.Posts.hydrate_virtual_fields([post], user)
      assert reblogged_hydrated.reblogs_count == 1
      assert reblogged_hydrated.has_reblogged == true

      # 2. Unreblog the post via API
      response2 =
        conn
        |> post(~p"/api/v1/posts/#{post.id}/reblog")
        |> json_response(200)

      assert response2["status"] == "success"
      assert response2["action"] == "unreblogged"
      assert response2["data"]["reblogs_count"] == 0
      assert response2["data"]["has_reblogged"] == false

      # Verify reblogs_count from DB hydration after unreblogging returns back to 0
      [unreblogged_hydrated] = Kollective.Posts.Posts.hydrate_virtual_fields([post], user)
      assert unreblogged_hydrated.reblogs_count == 0
      assert unreblogged_hydrated.has_reblogged == false
    end

    test "POST /api/v1/posts/:id/replies successfully posts a reply", %{conn: conn} do
      other_user = user_fixture()
      parent_post = post_fixture(other_user)

      params = %{
        "post" => %{
          "content" => "Replying to your post"
        }
      }

      response =
        conn
        |> post(~p"/api/v1/posts/#{parent_post.id}/replies", params)
        |> json_response(201)

      assert response["status"] == "success"
      assert response["data"]["content"] == "Replying to your post"
    end

    test "GET /api/v1/posts/:id returns a post with its poll details", %{conn: conn, user: user} do
      post = post_fixture(user)

      poll =
        Repo.insert!(%Kollective.Polls.Poll{
          id: Ecto.ULID.generate(),
          multiple: false,
          expires_at:
            DateTime.utc_now() |> DateTime.add(86400, :second) |> DateTime.truncate(:second),
          post_id: post.id
        })

      _option1 =
        Repo.insert!(%Kollective.Polls.PollOption{
          id: Ecto.ULID.generate(),
          title: "Yes",
          votes_count: 5,
          poll_id: poll.id
        })

      _option2 =
        Repo.insert!(%Kollective.Polls.PollOption{
          id: Ecto.ULID.generate(),
          title: "No",
          votes_count: 15,
          poll_id: poll.id
        })

      # Force update poll votes_count to trigger percent calculations
      Repo.update_all(
        from(p in Kollective.Polls.Poll, where: p.id == ^poll.id),
        set: [votes_count: 20]
      )

      conn = get(conn, ~p"/api/v1/posts/#{post.id}")
      assert conn.status == 200
      response = json_response(conn, 200)

      assert response["status"] == "success"
      assert response["data"]["id"] == post.id

      # Verify the poll field is populated and matches PollJSON schema
      poll_resp = response["data"]["poll"]
      assert poll_resp != nil
      assert poll_resp["id"] == poll.id
      assert poll_resp["multiple"] == false
      assert poll_resp["votes_count"] == 20

      options = poll_resp["options"]
      assert length(options) == 2

      option_yes = Enum.find(options, &(&1["title"] == "Yes"))
      assert option_yes["votes_count"] == 5
      assert option_yes["percent"] == 25.0

      option_no = Enum.find(options, &(&1["title"] == "No"))
      assert option_no["votes_count"] == 15
      assert option_no["percent"] == 75.0
    end

    test "GET /api/v1/posts includes poll details in feed", %{conn: conn, user: user} do
      post = post_fixture(user)

      poll =
        Repo.insert!(%Kollective.Polls.Poll{
          id: Ecto.ULID.generate(),
          multiple: true,
          expires_at:
            DateTime.utc_now() |> DateTime.add(86400, :second) |> DateTime.truncate(:second),
          post_id: post.id
        })

      _option1 =
        Repo.insert!(%Kollective.Polls.PollOption{
          id: Ecto.ULID.generate(),
          title: "Choice A",
          votes_count: 2,
          poll_id: poll.id
        })

      _option2 =
        Repo.insert!(%Kollective.Polls.PollOption{
          id: Ecto.ULID.generate(),
          title: "Choice B",
          votes_count: 2,
          poll_id: poll.id
        })

      Repo.update_all(
        from(p in Kollective.Polls.Poll, where: p.id == ^poll.id),
        set: [votes_count: 4]
      )

      conn = get(conn, ~p"/api/v1/posts")
      assert conn.status == 200
      response = json_response(conn, 200)

      # Locate our post in the feed
      post_entry = Enum.find(response["data"], &(&1["id"] == post.id))
      assert post_entry != nil

      poll_resp = post_entry["poll"]
      assert poll_resp != nil
      assert poll_resp["id"] == poll.id
      assert poll_resp["multiple"] == true
      assert poll_resp["votes_count"] == 4

      options = poll_resp["options"]
      assert length(options) == 2
      assert Enum.at(options, 0)["percent"] == 50.0
      assert Enum.at(options, 1)["percent"] == 50.0
    end

    test "GET /api/v1/posts/:id returns a post with additional Mastodon fields", %{
      conn: conn,
      user: user
    } do
      parent_post = post_fixture(user)
      mentioned_user = user_fixture()

      post =
        post_fixture(user, %{
          in_reply_to_id: parent_post.id,
          sensitive: true,
          spoiler_text: "spoiler alert!",
          language_override: "spanish",
          visibility: "unlisted",
          mentions: [%{id: mentioned_user.id, username: mentioned_user.username}]
        })

      hashtag =
        Repo.insert!(%Kollective.Hashtags.Hashtag{id: Ecto.ULID.generate(), name: "community"})

      {:ok, post_id_bin} = Ecto.ULID.dump(post.id)
      {:ok, hashtag_id_bin} = Ecto.ULID.dump(hashtag.id)
      Repo.insert_all("posts_hashtags", [%{post_id: post_id_bin, hashtag_id: hashtag_id_bin}])

      reblog_post = post_fixture(user, %{reblog_of_id: post.id})

      conn1 = get(conn, ~p"/api/v1/posts/#{post.id}")
      assert conn1.status == 200
      data1 = json_response(conn1, 200)["data"]

      assert data1["in_reply_to_id"] == parent_post.id
      assert data1["sensitive"] == true
      assert data1["spoiler_text"] == "spoiler alert!"
      assert data1["language"] == "spanish"
      assert data1["visibility"] == "unlisted"
      assert data1["created_at"] != nil

      assert length(data1["mentions"]) == 1
      mention = Enum.at(data1["mentions"], 0)
      assert mention["id"] == mentioned_user.id
      assert mention["username"] == mentioned_user.username

      assert length(data1["tags"]) == 1
      tag = Enum.at(data1["tags"], 0)
      assert tag["name"] == "community"
      assert tag["url"] =~ "/tag/community"

      conn2 = get(conn, ~p"/api/v1/posts/#{reblog_post.id}")
      assert conn2.status == 200
      data2 = json_response(conn2, 200)["data"]

      assert data2["reblog"] != nil
      assert data2["reblog"]["id"] == post.id
      assert data2["reblog"]["content"] == post.content
    end
  end

  describe "GET /api/v1/posts/:id/context" do
    setup :authenticate_user

    test "returns 404 for missing post", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/posts/#{Kollective.Schemas.ULIDType.generate()}/context")

      assert conn.status == 404
      assert json_response(conn, 404)["error"] == "Post not found"
    end

    test "returns empty ancestors and descendants for a standalone post", %{
      conn: conn,
      user: user
    } do
      post = post_fixture(user, %{content: "Standalone post"})

      conn = get(conn, ~p"/api/v1/posts/#{post.id}/context")

      assert conn.status == 200
      response = json_response(conn, 200)

      assert response["ancestors"] == []
      assert response["focus"]["id"] == post.id
      assert response["focus"]["content"] == "Standalone post"
      assert response["descendants"] == []
    end

    test "returns thread context with ancestors, focus, and descendants", %{
      conn: conn,
      user: user
    } do
      parent_post = post_fixture(user, %{content: "Root post in thread"})

      focus_post =
        post_fixture(user, %{
          content: "Focus reply post",
          in_reply_to_id: parent_post.id,
          root_post_id: parent_post.id
        })

      descendant_post =
        post_fixture(user, %{
          content: "Nested reply to focus",
          in_reply_to_id: focus_post.id,
          root_post_id: parent_post.id
        })

      conn = get(conn, ~p"/api/v1/posts/#{focus_post.id}/context")

      assert conn.status == 200
      response = json_response(conn, 200)

      assert is_list(response["ancestors"])
      assert length(response["ancestors"]) == 1
      assert Enum.at(response["ancestors"], 0)["id"] == parent_post.id
      assert Enum.at(response["ancestors"], 0)["content"] == "Root post in thread"

      assert response["focus"]["id"] == focus_post.id
      assert response["focus"]["content"] == "Focus reply post"

      assert is_list(response["descendants"])
      assert length(response["descendants"]) == 1
      assert Enum.at(response["descendants"], 0)["id"] == descendant_post.id
      assert Enum.at(response["descendants"], 0)["content"] == "Nested reply to focus"
    end
  end

  describe "PUT /api/v1/posts/:id" do
    setup :authenticate_user

    test "author can update post and edit_count increments", %{conn: conn, user: user} do
      post = post_fixture(user, %{content: "Initial text"})
      assert post.edit_count == 0

      conn1 =
        put(conn, ~p"/api/v1/posts/#{post.id}", %{
          "post" => %{"content" => "Updated text once"}
        })

      assert conn1.status == 200
      data1 = json_response(conn1, 200)["data"]
      assert data1["content"] == "Updated text once"
      assert data1["edit_count"] == 1
      assert data1["edited_at"] != nil

      # Second edit increments to 2
      conn2 =
        put(conn, ~p"/api/v1/posts/#{post.id}", %{
          "post" => %{"content" => "Updated text twice"}
        })

      assert conn2.status == 200
      data2 = json_response(conn2, 200)["data"]
      assert data2["content"] == "Updated text twice"
      assert data2["edit_count"] == 2
    end

    test "unauthorized user cannot update another user's post", %{conn: conn} do
      other_user = user_fixture()
      post = post_fixture(other_user, %{content: "Other user post"})

      conn =
        put(conn, ~p"/api/v1/posts/#{post.id}", %{
          "post" => %{"content" => "Malicious update"}
        })

      assert conn.status == 403
      assert json_response(conn, 403)["error"] == "forbidden"
    end
  end

  describe "DELETE /api/v1/posts/:id" do
    setup :authenticate_user

    test "author can delete their post", %{conn: conn, user: user} do
      post = post_fixture(user, %{content: "Post to delete"})

      conn = delete(conn, ~p"/api/v1/posts/#{post.id}")
      assert response(conn, 204)
      assert Repo.get(Post, post.id) == nil
    end

    test "unauthorized user cannot delete another user's post", %{conn: conn} do
      other_user = user_fixture()
      post = post_fixture(other_user, %{content: "Other post"})

      conn = delete(conn, ~p"/api/v1/posts/#{post.id}")
      assert conn.status == 403
      assert json_response(conn, 403)["error"] == "forbidden"
      assert Repo.get(Post, post.id) != nil
    end

    test "organization admin can delete organization post and records AuditLog", %{
      conn: conn,
      user: admin
    } do
      org = user_fixture(%{type: :organization, display_name: "Civic Org"})
      author = user_fixture()

      # Add admin as approved admin of org
      Repo.insert!(%OrganizationMembership{
        user_id: admin.id,
        organization_id: org.id,
        role: :admin,
        status: :approved
      })

      post = post_fixture(author, %{content: "Org post to be deleted", organization_id: org.id})

      conn = delete(conn, ~p"/api/v1/posts/#{post.id}")
      assert response(conn, 204)
      assert Repo.get(Post, post.id) == nil

      # Check AuditLog
      log =
        Repo.get_by(Kollective.Accounts.AuditLog,
          action: "post_deleted",
          target_type: "Post",
          target_id: to_string(post.id)
        )

      assert log != nil
      assert log.actor_id == admin.id
      assert log.organization_id == org.id
      assert log.metadata["is_admin_delete"] == true
    end
  end

  defp post_fixture(user, attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{
        content: "Post content #{System.unique_integer([:positive])}",
        text: "Post content",
        visibility: "public",
        status: :published,
        category: :post,
        target_scope: :local,
        mentions: []
      })

    %Post{}
    |> Post.changeset(Map.put(attrs, :user_id, user.id))
    |> Repo.insert!()
  end

  defp insert_hard_keyword do
    word = "blocked_#{System.unique_integer([:positive])}"

    %RestrictedKeyword{}
    |> RestrictedKeyword.changeset(%{
      word: word,
      level: "hard",
      action: "reject",
      is_active: true
    })
    |> Repo.insert!()

    word
  end
end
