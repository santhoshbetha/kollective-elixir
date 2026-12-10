defmodule KollectiveWeb.StateLifecycleTest do
  use KollectiveWeb.ConnCase, async: true

  import Ecto.Query
  import Kollective.Factory

  alias Kollective.Accounts.User
  alias Kollective.Accounts.UserLocationHistory
  alias Kollective.Repo

  setup :authenticate_user

  defp history_for(user) do
    Repo.all(
      from(h in UserLocationHistory,
        where: h.user_id == ^user.id,
        order_by: [asc: h.inserted_at]
      )
    )
  end

  defp district(level) do
    insert(:political_district,
      level: level,
      state: "Texas",
      country: "US",
      external_id: "TX-L#{level}-#{System.unique_integer([:positive])}"
    )
  end

  defp reload_and_authenticate(conn, user) do
    user = Repo.get!(User, user.id)
    {authenticate_conn(conn, user), user}
  end

  describe "state lifecycle" do
    test "street address is rejected before a state is saved", %{conn: conn} do
      response =
        conn
        |> patch(~p"/api/v1/me/political-location", %{
          "country" => "US",
          "street" => "123 Main St"
        })
        |> json_response(422)

      assert response["code"] == "STATE_REQUIRED"
      assert response["message"] =~ "State / Province"
    end

    test "initial state selection sets the lock, writes history, and unlocks the street address",
         %{conn: conn, user: user} do
      response =
        conn
        |> put(~p"/api/v1/user/location", %{"state" => "Texas", "country" => "US"})
        |> json_response(200)

      assert response["user"]["state"] == "Texas"
      assert response["user"]["state_locked"] == true
      assert is_binary(response["user"]["state_unlock_at"])

      user = Repo.get!(User, user.id)
      assert user.state == "Texas"
      assert %DateTime{} = user.state_updated_at

      assert [entry] = history_for(user)
      assert entry.change_reason == "initial_state_set"
      assert entry.previous_state == nil
      assert entry.new_state == "Texas"

      # Street address submissions are now allowed once the state is saved.
      d1 = district(1)
      d2 = district(2)
      d3 = district(3)
      {conn, _user} = reload_and_authenticate(conn, user)

      street_response =
        conn
        |> patch(~p"/api/v1/me/political-location", %{
          "country" => "US",
          "state" => "Texas",
          "street_address" => "123 Main St",
          "exact_lon" => -97.75,
          "exact_lat" => 30.25,
          "district_l1_id" => d1.id,
          "district_l2_id" => d2.id,
          "district_l3_id" => d3.id
        })
        |> json_response(200)

      assert street_response["user"]["street_address"] == "123 Main St"
    end

    test "changing state within 180 days returns STATE_LOCKED", %{conn: conn, user: user} do
      user =
        user
        |> Ecto.Changeset.change(
          state: "Texas",
          state_updated_at: DateTime.utc_now() |> DateTime.truncate(:second)
        )
        |> Repo.update!()

      {conn, _user} = reload_and_authenticate(conn, user)

      response =
        conn
        |> put(~p"/api/v1/user/location", %{"state" => "California", "country" => "US"})
        |> json_response(422)

      assert response["code"] == "STATE_LOCKED"
      assert response["message"] =~ "locked for 6 months"
      assert is_binary(response["next_eligible_at"])
      assert Repo.get!(User, user.id).state == "Texas"
    end

    test "changing state after 180 days resets street address and boundaries and records history",
         %{conn: conn, user: user} do
      d1 = district(1)
      d2 = district(2)
      d3 = district(3)

      user =
        user
        |> Ecto.Changeset.change(
          state: "Texas",
          state_updated_at:
            DateTime.utc_now()
            |> DateTime.add(-181 * 86_400, :second)
            |> DateTime.truncate(:second),
          street_address: "500 Congress Ave",
          city_name: "Austin",
          district_l1_id: d1.id,
          district_l2_id: d2.id,
          district_l3_id: d3.id
        )
        |> Repo.update!()

      {conn, _user} = reload_and_authenticate(conn, user)

      response =
        conn
        |> put(~p"/api/v1/user/location", %{"state" => "California", "country" => "US"})
        |> json_response(200)

      assert response["user"]["state"] == "California"
      assert response["user"]["street_address"] == nil
      assert response["user"]["city_id"] == nil
      assert response["user"]["state_locked"] == true

      user = Repo.get!(User, user.id)
      assert user.state == "California"
      assert user.street_address == nil
      assert user.city_name == nil
      assert user.district_l1_id == nil
      assert user.district_l2_id == nil
      assert user.district_l3_id == nil

      assert [entry] = history_for(user)
      assert entry.change_reason == "state_changed_after_cooldown"
      assert entry.previous_state == "Texas"
      assert entry.new_state == "California"
      assert entry.previous_street_address == "500 Congress Ave"
      assert entry.previous_city == "Austin"
      assert entry.previous_districts["origin_district_l1"] == d1.id
      assert entry.previous_districts["origin_district_l2"] == d2.id
      assert entry.previous_districts["origin_district_l3"] == d3.id
    end

    test "reset endpoint clears street address while preserving the saved state", %{
      conn: conn,
      user: user
    } do
      user =
        user
        |> Ecto.Changeset.change(
          state: "Texas",
          state_updated_at: DateTime.utc_now() |> DateTime.truncate(:second),
          street_address: "500 Congress Ave",
          city_name: "Austin"
        )
        |> Repo.update!()

      {conn, _user} = reload_and_authenticate(conn, user)

      response =
        conn
        |> post(~p"/api/v1/user/location/reset")
        |> json_response(200)

      assert response["user"]["state"] == "Texas"
      assert response["user"]["street_address"] == nil
      assert response["user"]["city_name"] == nil

      user = Repo.get!(User, user.id)
      assert user.state == "Texas"
      assert user.street_address == nil
      assert user.city_name == nil
      assert [entry] = history_for(user)
      assert entry.change_reason == "street_address_reset"
      assert entry.previous_street_address == "500 Congress Ave"
    end

    test "rejects a state that does not belong to the registered country", %{
      conn: conn,
      user: user
    } do
      {conn, _user} = reload_and_authenticate(conn, user)

      response =
        conn
        |> put(~p"/api/v1/user/location", %{"state" => "California", "country" => "India"})
        |> json_response(422)

      assert response["code"] == "STATE_COUNTRY_MISMATCH"
      assert Repo.get!(User, user.id).state == nil
    end
  end

  describe "state-scoped feeds require a saved state" do
    test "posts and events return empty for state scope when user.state is nil", %{
      conn: conn,
      user: user
    } do
      author = insert(:user, state: "Texas", origin_state: "Texas")

      insert(:post,
        author: author,
        content: "Texas state community update",
        target_scope: :state,
        origin_state: "Texas",
        origin_country: "US",
        visibility: "public"
      )

      insert(:event,
        user: author,
        title: "Texas State Town Hall",
        target_scope: :state,
        origin_state: "Texas",
        origin_country: "US",
        event_status: "published"
      )

      {conn, _user} = reload_and_authenticate(conn, user)
      assert Repo.get!(User, user.id).state == nil

      posts = conn |> get(~p"/api/v1/posts?scope=state") |> json_response(200)
      events = conn |> get(~p"/api/v1/events?scope=state") |> json_response(200)

      assert posts["data"] == []
      assert events["data"] == []
    end

    test "state-scoped posts and events return once the user has a state", %{
      conn: conn,
      user: user
    } do
      author = insert(:user, state: "Texas", origin_state: "Texas")

      post =
        insert(:post,
          author: author,
          content: "Texas state community update",
          target_scope: :state,
          origin_state: "Texas",
          origin_country: "US",
          visibility: "public"
        )

      event =
        insert(:event,
          user: author,
          title: "Texas State Town Hall",
          target_scope: :state,
          origin_state: "Texas",
          origin_country: "US",
          event_status: "published"
        )

      user =
        user
        |> Ecto.Changeset.change(
          state: "Texas",
          state_updated_at: DateTime.utc_now() |> DateTime.truncate(:second)
        )
        |> Repo.update!()

      {conn, _user} = reload_and_authenticate(conn, user)

      posts = conn |> get(~p"/api/v1/posts?scope=state") |> json_response(200)
      events = conn |> get(~p"/api/v1/events?scope=state") |> json_response(200)

      assert Enum.any?(posts["data"], &(&1["id"] == to_string(post.id)))
      assert Enum.any?(events["data"], &(&1["id"] == to_string(event.id)))
    end
  end
end
