defmodule KollectiveWeb.ConversationDmPrivacyTest do
  use KollectiveWeb.ConnCase, async: true

  import Kollective.Factory

  alias Kollective.Accounts.User
  alias Kollective.Chats.Conversation
  alias Kollective.Repo

  setup :authenticate_user

  defp recipient(attrs \\ %{}) do
    user = insert(:user)
    Repo.update!(Ecto.Changeset.change(user, attrs))
  end

  defp follow(recipient, sender) do
    insert(:user_relationship,
      source_id: recipient.id,
      target_id: sender.id,
      type: "follow"
    )
  end

  defp post_dm(conn, recipient) do
    conn
    |> post(~p"/api/v1/conversations", %{"username" => recipient.username})
  end

  describe "POST /api/v1/conversations dm_privacy tiers" do
    test "everyone creates a pending request for unfollowed senders", %{conn: conn, user: sender} do
      target = recipient(%{dm_privacy: "everyone"})

      response = post_dm(conn, target) |> json_response(200)

      assert response["status"] == "pending"
      assert response["is_request"] == true

      conversation = Repo.get!(Conversation, response["id"])
      assert conversation.status == "pending"
      assert conversation.is_request == true
      assert conversation.requested_by_id == sender.id
    end

    test "everyone opens active when the recipient already follows the sender", %{
      conn: conn,
      user: sender
    } do
      target = recipient(%{dm_privacy: "everyone"})
      follow(target, sender)

      response = post_dm(conn, target) |> json_response(200)

      assert response["status"] == "active"
      assert response["is_request"] == false
    end

    test "following_only rejects unfollowed senders and allows followed senders", %{
      conn: conn,
      user: sender
    } do
      target = recipient(%{dm_privacy: "following_only"})

      assert post_dm(conn, target) |> json_response(403) |> Map.get("code") == "DM_RESTRICTED"

      follow(target, sender)
      assert post_dm(conn, target) |> json_response(200) |> Map.get("status") == "active"
    end

    test "off rejects all new DMs even from followed accounts", %{conn: conn, user: sender} do
      target = recipient(%{dm_privacy: "off"})
      follow(target, sender)

      response = post_dm(conn, target) |> json_response(403)

      assert response["code"] == "DM_RESTRICTED"
      assert response["message"] =~ "not accepting direct messages"
    end

    test "local_and_state allows same-state members and rejects outsiders", %{
      conn: conn,
      user: sender
    } do
      sender = Repo.update!(Ecto.Changeset.change(sender, state: "TX", city_name: "Austin"))
      conn = authenticate_conn(conn, sender)

      local = recipient(%{dm_privacy: "local_and_state", state: "TX", city_name: "Dallas"})
      outsider = recipient(%{dm_privacy: "local_and_state", state: "CA", city_name: "San Diego"})

      assert post_dm(conn, local) |> json_response(200) |> Map.get("status") == "pending"
      assert post_dm(conn, outsider) |> json_response(403) |> Map.get("code") == "DM_RESTRICTED"
    end
  end

  describe "profile can_message serialization" do
    test "reflects the recipient's dm_privacy tier", %{conn: conn} do
      open_target = recipient(%{dm_privacy: "everyone"})
      closed_target = recipient(%{dm_privacy: "off"})

      open_profile =
        conn
        |> get(~p"/api/v1/accounts/#{open_target.username}")
        |> json_response(200)

      closed_profile =
        conn
        |> get(~p"/api/v1/accounts/#{closed_target.username}")
        |> json_response(200)

      assert open_profile["data"]["can_message"] == true
      assert closed_profile["data"]["can_message"] == false
      assert closed_profile["data"]["dm_privacy"] == "off"
    end

    test "settings update persists dm_privacy and /me exposes it", %{conn: conn, user: sender} do
      conn
      |> post(~p"/api/v1/settings/preferences", %{"dm_privacy" => "off"})
      |> json_response(200)

      updated = Repo.get!(User, sender.id)
      assert updated.dm_privacy == "off"

      me_conn = authenticate_conn(conn, updated)

      response =
        me_conn
        |> get(~p"/api/v1/me")
        |> json_response(200)

      assert response["data"]["dm_privacy"] == "off"
      assert response["data"]["can_message"] == false
    end
  end

  describe "request accept / decline" do
    test "the recipient can accept a pending request", %{conn: conn, user: sender} do
      target = recipient(%{dm_privacy: "everyone"})
      created = post_dm(conn, target) |> json_response(200)

      recipient_conn = authenticate_conn(conn, target)

      response =
        recipient_conn
        |> patch("/api/v1/conversations/#{created["id"]}/accept")
        |> json_response(200)

      assert response["status"] == "success"

      conversation = Repo.get!(Conversation, created["id"])
      assert conversation.status == "active"
      assert conversation.is_request == false
      assert conversation.requested_by_id == sender.id
    end

    test "the requester cannot accept their own request", %{conn: conn, user: sender} do
      target = recipient(%{dm_privacy: "everyone"})
      created = post_dm(conn, target) |> json_response(200)

      response =
        conn
        |> patch("/api/v1/conversations/#{created["id"]}/accept")
        |> json_response(403)

      assert response["code"] == "DM_REQUEST_OWNER"
    end

    test "the recipient can decline/delete a pending request", %{conn: conn} do
      target = recipient(%{dm_privacy: "everyone"})
      created = post_dm(conn, target) |> json_response(200)

      recipient_conn = authenticate_conn(conn, target)

      recipient_conn
      |> delete("/api/v1/conversations/#{created["id"]}")
      |> json_response(200)

      assert Repo.get(Conversation, created["id"]) == nil
    end
  end
end
