defmodule KollectiveWeb.NotificationControllerTest do
  use KollectiveWeb.ConnCase, async: true

  import Kollective.Factory

  describe "unauthenticated activity notification endpoints" do
    test "GET /api/v1/notifications returns 401", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/notifications")

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end

    test "GET /api/v1/notifications/unread_count returns 401", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/notifications/unread_count")

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end

    test "POST /api/v1/notifications/mark_as_read returns 401", %{conn: conn} do
      conn = post(conn, ~p"/api/v1/notifications/mark_as_read")

      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end
  end

  describe "authenticated activity notification endpoints" do
    setup :authenticate_user

    test "GET /api/v1/notifications lists chronological notifications", %{conn: conn, user: user} do
      # Insert notifications for the user
      n1 = insert(:notification, user: user, read: false)
      n2 = insert(:notification, user: user, read: true)

      response =
        conn
        |> get(~p"/api/v1/notifications")
        |> json_response(200)

      assert response["status"] == "success"
      assert is_list(response["data"])

      # Should return both notifications
      ids = Enum.map(response["data"], & &1["id"])
      assert to_string(n1.id) in ids
      assert to_string(n2.id) in ids
    end

    test "GET /api/v1/notifications cursor pagination returns distinct pages and terminates", %{
      conn: conn,
      user: user
    } do
      n1 = insert(:notification, user: user, read: false)
      n2 = insert(:notification, user: user, read: false)
      n3 = insert(:notification, user: user, read: false)

      all_ids = Enum.sort([to_string(n1.id), to_string(n2.id), to_string(n3.id)], :desc)

      # Page 1: exactly `limit` rows, newest first, more rows remain.
      page1 =
        conn
        |> get(~p"/api/v1/notifications", %{"limit" => "2"})
        |> json_response(200)

      assert page1["has_more"] == true
      assert length(page1["data"]) == 2

      page1_ids = Enum.map(page1["data"], & &1["id"])
      assert page1_ids == Enum.take(all_ids, 2)
      assert page1["next_cursor"] == List.last(page1_ids)

      # Page 2: strictly below the cursor, no overlap with page 1.
      page2 =
        conn
        |> get(~p"/api/v1/notifications", %{
          "limit" => "2",
          "cursor" => page1["next_cursor"]
        })
        |> json_response(200)

      page2_ids = Enum.map(page2["data"], & &1["id"])

      assert page2["has_more"] == false
      assert page2["next_cursor"] == nil
      assert page2_ids == Enum.take(all_ids, -1)
      assert page1_ids ++ page2_ids == all_ids

      # Page 3: the exhausted cursor returns an empty terminal page instead of
      # replaying page 1 (the historical infinite-scroll bug).
      page3 =
        conn
        |> get(~p"/api/v1/notifications", %{
          "limit" => "2",
          "cursor" => List.last(page2_ids)
        })
        |> json_response(200)

      assert page3["data"] == []
      assert page3["has_more"] == false
      assert page3["next_cursor"] == nil
    end

    test "GET /api/v1/notifications accepts the legacy max_id cursor alias", %{
      conn: conn,
      user: user
    } do
      n1 = insert(:notification, user: user, read: false)
      n2 = insert(:notification, user: user, read: false)

      all_ids = Enum.sort([to_string(n1.id), to_string(n2.id)], :desc)

      page1 =
        conn
        |> get(~p"/api/v1/notifications", %{"limit" => "1"})
        |> json_response(200)

      assert [first_id] = Enum.map(page1["data"], & &1["id"])
      assert first_id == Enum.at(all_ids, 0)
      assert page1["next_cursor"] == first_id
      assert page1["has_more"] == true

      page2 =
        conn
        |> get(~p"/api/v1/notifications", %{
          "limit" => "1",
          "max_id" => page1["next_cursor"]
        })
        |> json_response(200)

      assert Enum.map(page2["data"], & &1["id"]) == Enum.take(all_ids, -1)
      assert page2["has_more"] == false
      assert page2["next_cursor"] == nil
    end

    test "GET /api/v1/notifications clamps limit and handles invalid values", %{
      conn: conn,
      user: user
    } do
      _n1 = insert(:notification, user: user, read: false)

      zero_page =
        conn
        |> get(~p"/api/v1/notifications", %{"limit" => "0"})
        |> json_response(200)

      assert length(zero_page["data"]) == 1
      assert zero_page["has_more"] == false
      assert zero_page["next_cursor"] == nil

      invalid_page =
        conn
        |> get(~p"/api/v1/notifications", %{"limit" => "not-a-number"})
        |> json_response(200)

      assert length(invalid_page["data"]) == 1
      assert invalid_page["has_more"] == false
    end

    test "GET /api/v1/notifications/unread_count returns unread count", %{conn: conn, user: user} do
      # Insert read and unread notifications
      _n1 = insert(:notification, user: user, read: false)
      _n2 = insert(:notification, user: user, read: false)
      _n3 = insert(:notification, user: user, read: true)

      response =
        conn
        |> get(~p"/api/v1/notifications/unread_count")
        |> json_response(200)

      assert response["status"] == "success"
      assert response["count"] == 2
    end

    test "POST /api/v1/notifications/:id/mark_as_read marks one notification as read", %{
      conn: conn,
      user: user
    } do
      target = insert(:notification, user: user, read: false)
      untouched = insert(:notification, user: user, read: false)

      response =
        conn
        |> post("/api/v1/notifications/#{target.id}/mark_as_read")
        |> json_response(200)

      assert response["status"] == "success"
      assert response["marked"] == true
      assert response["id"] == to_string(target.id)

      assert Kollective.Repo.get(Kollective.Notifications.Notification, target.id).read == true

      assert Kollective.Repo.get(Kollective.Notifications.Notification, untouched.id).read ==
               false
    end

    test "POST /api/v1/notifications/mark_as_read marks all unread as read", %{
      conn: conn,
      user: user
    } do
      _n1 = insert(:notification, user: user, read: false)
      _n2 = insert(:notification, user: user, read: false)
      _n3 = insert(:notification, user: user, read: true)

      response =
        conn
        |> post("/api/v1/notifications/mark_as_read")
        |> json_response(200)

      assert response["status"] == "success"
      assert response["message"] =~ "2 notifications marked as read"

      # Verify count is now 0
      count_response =
        conn
        |> get("/api/v1/notifications/unread_count")
        |> json_response(200)

      assert count_response["count"] == 0
    end
  end
end
