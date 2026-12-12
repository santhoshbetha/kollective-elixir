defmodule KollectiveWeb.OrgContextScopingTest do
  use KollectiveWeb.ConnCase, async: true

  import Kollective.Factory
  import Ecto.Query

  alias Kollective.Repo
  alias Kollective.Accounts.Accounts
  alias Kollective.Accounts.OrganizationMembership
  alias Kollective.Posts.Posts
  alias Kollective.Notifications.Notification

  setup :authenticate_user

  setup %{user: user} do
    org =
      insert(:user,
        type: :organization,
        username: "scoped_org",
        display_name: "Scoped Org"
      )

    Repo.insert!(%OrganizationMembership{
      user_id: user.id,
      organization_id: org.id,
      role: :owner,
      status: :approved
    })

    contributor = insert(:user)
    other_admin = insert(:user)

    Repo.insert!(%OrganizationMembership{
      user_id: contributor.id,
      organization_id: org.id,
      role: :contributor,
      status: :approved
    })

    Repo.insert!(%OrganizationMembership{
      user_id: other_admin.id,
      organization_id: org.id,
      role: :admin,
      status: :approved
    })

    {:ok, org: org, contributor: contributor, other_admin: other_admin}
  end

  defp org_conn(conn, user, org) do
    token = Accounts.generate_user_session_token(user, org.id)

    conn
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("x-active-account-id", to_string(org.id))
    |> put_req_header("x-organization-id", to_string(org.id))
  end

  describe "organization mute/block RBAC" do
    test "contributors can read the organization block list", %{
      conn: conn,
      contributor: contributor,
      org: org
    } do
      conn =
        build_conn()
        |> org_conn(contributor, org)
        |> get(~p"/api/v1/privacy/blocks")

      assert conn.status == 200
      assert json_response(conn, 200)["status"] == "success"
    end

    test "contributors cannot mute or block accounts", %{
      conn: conn,
      contributor: contributor,
      org: org
    } do
      target = insert(:user)

      for type <- ["mute", "block"] do
        response =
          build_conn()
          |> org_conn(contributor, org)
          |> post(~p"/api/v1/relationships/toggle", %{
            "target_id" => target.id,
            "type" => type
          })

        assert response.status == 403
        assert json_response(response, 403)["message"] =~ ~r/administrators|Admins/i
      end
    end

    test "owners can mute accounts", %{conn: conn, user: user, org: org} do
      target = insert(:user)

      conn =
        conn
        |> org_conn(user, org)
        |> post(~p"/api/v1/relationships/toggle", %{
          "target_id" => target.id,
          "type" => "mute"
        })

      assert conn.status == 200
      assert json_response(conn, 200)["status"] == "success"
    end
  end

  describe "organization team RBAC" do
    test "contributors cannot remove members", %{
      conn: conn,
      contributor: contributor,
      org: org
    } do
      conn =
        build_conn()
        |> org_conn(contributor, org)
        |> delete(~p"/api/v1/org-settings/members/#{contributor.id}")

      assert conn.status == 403
    end

    test "contributors cannot change roles or approve join requests", %{
      conn: conn,
      contributor: contributor,
      org: org,
      other_admin: other_admin
    } do
      role_conn =
        build_conn()
        |> org_conn(contributor, org)
        |> post(~p"/api/v1/organizations/#{org.id}/members/#{other_admin.id}/role", %{
          "new_role" => "contributor"
        })

      assert role_conn.status == 403

      requests_conn =
        build_conn()
        |> org_conn(contributor, org)
        |> get(~p"/api/v1/organizations/#{org.id}/requests")

      assert requests_conn.status == 403
    end

    test "admins can promote contributors to admin", %{
      conn: conn,
      other_admin: other_admin,
      org: org,
      contributor: contributor
    } do
      conn =
        conn
        |> org_conn(other_admin, org)
        |> post(~p"/api/v1/organizations/#{org.id}/members/#{contributor.id}/role", %{
          "new_role" => "admin"
        })

      assert conn.status == 200

      membership =
        Repo.get_by(OrganizationMembership, user_id: contributor.id, organization_id: org.id)

      assert membership.role == :admin
    end

    test "role changes cannot assign or demote ownership", %{
      conn: conn,
      user: user,
      org: org,
      contributor: contributor
    } do
      assign_owner =
        conn
        |> org_conn(user, org)
        |> post(~p"/api/v1/organizations/#{org.id}/members/#{contributor.id}/role", %{
          "new_role" => "owner"
        })

      assert assign_owner.status == 400
      assert json_response(assign_owner, 400)["message"] =~ "Transfer Ownership"

      demote_owner =
        build_conn()
        |> org_conn(user, org)
        |> post(~p"/api/v1/organizations/#{org.id}/members/#{user.id}/role", %{
          "new_role" => "admin"
        })

      assert demote_owner.status == 400
    end
  end

  describe "organization-scoped bookmarks" do
    test "bookmark feed reads the organization's bookmarks, not the personal user's", %{
      conn: conn,
      user: user,
      org: org
    } do
      personal_post = insert(:post, author: build(:user))
      org_post = insert(:post, author: build(:user))

      insert(:post_bookmark, user: user, post: personal_post)
      insert(:post_bookmark, user: org, post: org_post)

      response =
        conn
        |> org_conn(user, org)
        |> get(~p"/api/v1/bookmarks")

      assert response.status == 200
      ids = response |> json_response(200) |> Map.get("data") |> Enum.map(& &1["id"])

      assert org_post.id in ids
      refute personal_post.id in ids
    end
  end

  describe "organization-scoped home following graph" do
    test "home feed follows the organization's follow graph", %{user: user, org: org} do
      org_followed = insert(:user, username: "org_followed")
      personal_followed = insert(:user, username: "personal_followed")

      now = DateTime.utc_now() |> DateTime.truncate(:second)

      org_post =
        insert(:post,
          author: org_followed,
          content: "org graph post",
          status: :published,
          visibility: "public",
          published_at: now
        )

      personal_post =
        insert(:post,
          author: personal_followed,
          content: "personal graph post",
          status: :published,
          visibility: "public",
          published_at: DateTime.add(now, -1, :second)
        )

      insert(:user_relationship, source_id: org.id, target_id: org_followed.id, type: "follow")

      insert(:user_relationship,
        source_id: user.id,
        target_id: personal_followed.id,
        type: "follow"
      )

      org_entries = Posts.list_home_feed(org, limit: 20) |> Map.get(:entries)
      personal_entries = Posts.list_home_feed(user, limit: 20) |> Map.get(:entries)

      org_ids = Enum.map(org_entries, & &1.post.id)
      personal_ids = Enum.map(personal_entries, & &1.post.id)

      assert org_post.id in org_ids
      refute personal_post.id in org_ids
      assert personal_post.id in personal_ids
      refute org_post.id in personal_ids
    end
  end

  describe "organization-scoped notifications" do
    test "contributors do not receive owner/admin-only membership alerts", %{
      conn: conn,
      contributor: contributor,
      org: org,
      user: user
    } do
      actor = insert(:user)

      {:ok, social} =
        Kollective.Notifications.Notifications.notify(
          org.id,
          actor.id,
          "like",
          %{organization_id: org.id, target_id: Ecto.ULID.generate(), target_type: "Post"}
        )

      # This type is not in the schema enum, so insert it directly to prove the
      # contributor filter excludes admin-only alert categories.
      membership_alert =
        Repo.insert!(%Notification{
          user_id: org.id,
          actor_id: actor.id,
          type: "member_joined",
          organization_id: org.id,
          metadata: %{"preview" => "admin only"},
          target_id: Ecto.ULID.generate(),
          target_type: "Post"
        })

      # Sanity: owner sees both rows.
      owner_response =
        conn
        |> org_conn(user, org)
        |> get(~p"/api/v1/notifications")

      owner_ids = owner_response |> json_response(200) |> Map.get("data") |> Enum.map(& &1["id"])
      assert social.id in owner_ids
      assert membership_alert.id in owner_ids

      contributor_response =
        build_conn()
        |> org_conn(contributor, org)
        |> get(~p"/api/v1/notifications")

      contributor_ids =
        contributor_response |> json_response(200) |> Map.get("data") |> Enum.map(& &1["id"])

      assert social.id in contributor_ids
      refute membership_alert.id in contributor_ids
      assert Repo.get!(Notification, membership_alert.id)
    end
  end
end
