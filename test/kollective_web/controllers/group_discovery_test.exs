defmodule KollectiveWeb.GroupDiscoveryTest do
  use KollectiveWeb.ConnCase, async: true

  import Kollective.Factory
  import Ecto.Query

  alias Kollective.Chats.Participant
  alias Kollective.Repo

  setup :authenticate_user

  defp update_user(user, attrs) do
    user
    |> Ecto.Changeset.change(attrs)
    |> Repo.update!()
  end

  defp create_group(creator, attrs \\ %{}) do
    group =
      insert(
        :conversation,
        Map.merge(
          %{
            is_group: true,
            visibility: "public",
            title: "Room #{System.unique_integer([:positive])}",
            creator_id: creator.id
          },
          attrs
        )
      )

    Repo.insert!(%Participant{conversation_id: group.id, user_id: creator.id})
    group
  end

  defp discover(conn, params \\ %{}) do
    query = URI.encode_query(params)

    conn
    |> get("/api/v1/conversations/groups/discover?" <> query)
    |> json_response(200)
  end

  describe "GET /api/v1/conversations/groups/discover" do
    test "private rooms never leak into the directory", %{conn: conn, user: viewer} do
      creator = insert(:user)
      private_room = create_group(creator, %{visibility: "private", title: "Secret Cell"})
      conn = authenticate_conn(conn, viewer)

      response = discover(conn)
      ids = Enum.map(response["data"], & &1["id"])

      refute private_room.id in ids
      assert response["data"] == []
    end

    test "public rooms are visible to every member with creator and member metadata", %{
      conn: conn,
      user: viewer
    } do
      creator = insert(:user, %{display_name: "Organizer One", is_verified: true})
      public_room = create_group(creator, %{visibility: "public", topic: "housing"})
      conn = authenticate_conn(conn, viewer)

      response = discover(conn, %{"tab" => "public"})
      [card] = response["data"]

      assert card["id"] == public_room.id
      assert card["visibility"] == "public"
      assert card["visibility_label"] == "Public Civic Room"
      assert card["topic"] == "housing"
      assert card["is_member"] == false
      assert card["member_count"] == 1
      assert card["creator"]["id"] == creator.id
      assert card["creator"]["name"] == "Organizer One"
    end

    test "local rooms are visible only to matching residents", %{
      conn: conn,
      user: viewer
    } do
      creator = insert(:user, %{state: "TX", city_name: "Austin"})

      local_room =
        create_group(creator, %{
          visibility: "local_room",
          state: "TX",
          city: "Austin",
          district_codes: ["TX-10"]
        })

      resident = update_user(viewer, %{state: "TX", city_name: "Dallas"})
      resident_conn = authenticate_conn(conn, resident)

      [card] = discover(resident_conn, %{"tab" => "local"})["data"]
      assert card["id"] == local_room.id
      assert card["visibility_label"] == "Local Civic Room"
      assert card["jurisdiction_label"] =~ "Austin"

      outsider = insert(:user, %{state: "CA", city_name: "San Diego"})
      outsider_conn = authenticate_conn(conn, outsider)

      assert discover(outsider_conn, %{"tab" => "local"})["data"] == []
      assert discover(outsider_conn, %{"tab" => "all"})["data"] == []
    end

    test "search and topic filters narrow results", %{conn: conn, user: viewer} do
      creator = insert(:user)

      _housing =
        create_group(creator, %{visibility: "public", topic: "housing", title: "Tenants United"})

      _transit =
        create_group(creator, %{visibility: "public", topic: "transit", title: "Bus Riders"})

      conn = authenticate_conn(conn, viewer)

      by_topic = discover(conn, %{"topic" => "housing"})["data"]
      assert Enum.map(by_topic, & &1["topic"]) == ["housing"]

      by_query = discover(conn, %{"q" => "Bus Riders"})["data"]
      assert Enum.map(by_query, & &1["title"]) == ["Bus Riders"]
    end
  end

  describe "POST /api/v1/conversations/:id/join" do
    test "private rooms reject direct joins", %{conn: conn, user: viewer} do
      creator = insert(:user)
      private_room = create_group(creator, %{visibility: "private"})
      conn = authenticate_conn(conn, viewer)

      response =
        conn
        |> post(~p"/api/v1/conversations/#{private_room.id}/join")
        |> json_response(403)

      assert response["code"] == "GROUP_INVITE_ONLY"
      assert response["message"] == "This group is invite-only"
      refute Repo.get_by(Participant, conversation_id: private_room.id, user_id: viewer.id)
    end

    test "public rooms allow 1-click joining and are idempotent", %{
      conn: conn,
      user: viewer
    } do
      creator = insert(:user)
      public_room = create_group(creator, %{visibility: "public"})
      conn = authenticate_conn(conn, viewer)

      first =
        conn
        |> post(~p"/api/v1/conversations/#{public_room.id}/join")
        |> json_response(200)

      assert first["data"]["is_member"] == true
      assert first["data"]["member_count"] == 2

      second =
        conn
        |> post(~p"/api/v1/conversations/#{public_room.id}/join")
        |> json_response(200)

      assert second["data"]["is_member"] == true

      members =
        Repo.all(
          from(p in Participant,
            where: p.conversation_id == ^public_room.id and p.user_id == ^viewer.id
          )
        )

      assert length(members) == 1
    end

    test "local rooms reject out-of-area joins and accept residents", %{
      conn: conn,
      user: viewer
    } do
      creator = insert(:user, %{state: "TX", city_name: "Austin"})

      local_room =
        create_group(creator, %{
          visibility: "local_room",
          state: "TX",
          city: "Austin"
        })

      outsider = insert(:user, %{state: "CA", city_name: "San Diego"})
      outsider_conn = authenticate_conn(conn, outsider)

      response =
        outsider_conn
        |> post(~p"/api/v1/conversations/#{local_room.id}/join")
        |> json_response(403)

      assert response["code"] == "GROUP_LOCAL_ONLY"
      assert response["message"] == "This room is restricted to local residents"

      resident = update_user(viewer, %{state: "TX", city_name: "Austin"})
      resident_conn = authenticate_conn(conn, resident)

      joined =
        resident_conn
        |> post(~p"/api/v1/conversations/#{local_room.id}/join")
        |> json_response(200)

      assert joined["data"]["is_member"] == true
    end
  end
end
