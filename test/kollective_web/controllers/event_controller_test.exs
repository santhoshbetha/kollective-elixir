defmodule KollectiveWeb.EventControllerTest do
  use KollectiveWeb.ConnCase, async: true

  import Kollective.Factory
  import Req.Test

  alias Kollective.Moderation.RestrictedKeyword
  alias Kollective.Repo

  setup %{conn: conn} do
    stub(Kollective.Services.GeocodioClient, fn conn ->
      json(conn, %{
        "results" => [%{"response" => %{"input" => %{}}, "response_status" => "success"}]
      })
    end)

    user = insert(:user)

    authenticated_conn =
      conn
      |> put_req_header("accept", "application/json")
      |> assign(:current_user, user)
      |> assign(:current_scope, %{user: user})

    {:ok, conn: authenticated_conn, user: user}
  end

  describe "authentication" do
    test "GET /api/v1/events returns 401 for unauthenticated requests" do
      conn = build_conn() |> get(~p"/api/v1/events")
      assert conn.status == 401
    end
  end

  describe "index/2" do
    test "returns a serialized list for authenticated requests", %{conn: conn, user: user} do
      _event = insert(:event, created_by: user.id, user: user, join_mode: "free")

      response = conn |> get(~p"/api/v1/events") |> json_response(200)

      assert is_list(response["data"])
    end

    test "serializes full location fields for local, state, and national events", %{
      conn: conn,
      user: user
    } do
      _local =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "Local TX Event",
          street: "100 Congress Ave",
          city_name: "Austin",
          origin_state: "TX",
          origin_country: "US",
          target_scope: :local,
          participation_format: "in_person"
        )

      _state =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "State Fullname Event",
          street: "200 Main St",
          city_name: "Dallas",
          origin_state: "Texas",
          origin_country: "US",
          target_scope: :state,
          participation_format: "in_person"
        )

      _national =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "National Virtual Event",
          city_name: "Austin",
          origin_state: "TX",
          origin_country: "US",
          target_scope: :country,
          participation_format: "online_virtual",
          location_url: "https://example.com/stream"
        )

      response = conn |> get(~p"/api/v1/events") |> json_response(200)

      by_title =
        response["data"]
        |> Enum.filter(&is_binary(&1["title"]))
        |> Map.new(&{&1["title"], &1})

      local = by_title["Local TX Event"]
      assert local["address"] == "100 Congress Ave"
      assert local["city"] == "Austin"
      assert local["state"] == "TX"
      assert local["country"] == "US"
      assert local["is_online"] == false

      state = by_title["State Fullname Event"]
      assert state["city"] == "Dallas"
      assert state["state"] == "Texas"

      national = by_title["National Virtual Event"]
      assert national["is_online"] == true
      assert national["stream_url"] == "https://example.com/stream"
      assert national["city"] == "Austin"
      assert national["country"] == "US"

      # All three scopes are present in the index payload, so no scope can be
      # silently dropped before the client-side scope filter runs.
      assert Map.has_key?(by_title, "Local TX Event")
      assert Map.has_key?(by_title, "State Fullname Event")
      assert Map.has_key?(by_title, "National Virtual Event")
    end
  end

  describe "geographic scope partitioning" do
    test "a user without a street address or constituencies gets an empty Local feed",
         %{conn: conn} do
      # Reproduces the reported bug: `location`/`city_name` say "San Francisco"
      # but no street address or district IDs were resolved.
      user =
        insert(:user,
          state: "Connecticut",
          city_name: "San Francisco",
          street_address: nil,
          country: "US"
        )

      conn = assign(conn, :current_user, user)
      conn = assign(conn, :current_scope, %{user: user})

      _event =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "San Francisco Local",
          city_name: "San Francisco",
          origin_state: "CA",
          origin_country: "US",
          target_scope: :local
        )

      response = conn |> get("/api/v1/events?scope=local") |> json_response(200)
      assert response["data"] == []
    end

    test "Local, State, and National partition country events with zero overlap",
         %{conn: conn} do
      user =
        insert(:user,
          state: "TX",
          city_name: "Austin",
          street_address: "100 Congress Ave",
          country: "US"
        )

      conn =
        conn
        |> assign(:current_user, user)
        |> assign(:current_scope, %{user: user})

      _local =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "Local Austin",
          city_name: "Austin",
          origin_state: "TX",
          origin_country: "US",
          target_scope: :local
        )

      _state =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "State Dallas",
          city_name: "Dallas",
          origin_state: "Texas",
          origin_country: "US",
          target_scope: :state
        )

      _national =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "National Miami",
          city_name: "Miami",
          origin_state: "FL",
          origin_country: "US",
          target_scope: :country
        )

      _world =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "World London",
          city_name: "London",
          origin_state: "England",
          origin_country: "GB",
          target_scope: :world
        )

      titles = fn scope ->
        conn
        |> get("/api/v1/events?scope=#{scope}")
        |> json_response(200)
        |> Map.fetch!("data")
        |> Enum.map(& &1["title"])
        |> Enum.sort()
      end

      local = titles.("local")
      state = titles.("state")
      national = titles.("national")
      all = titles.("all")

      assert local == ["Local Austin"]
      assert state == ["State Dallas"]
      assert national == ["National Miami"]

      # All is domestic-only: World London (GB) is intentionally excluded.
      assert all == ["Local Austin", "National Miami", "State Dallas"]

      # Local + State + National exactly cover the user's country, with no
      # duplicates and no event falling through a gap.
      country_events = Enum.sort(local ++ state ++ national)
      assert country_events == ["Local Austin", "National Miami", "State Dallas"]
      assert length(country_events) == length(Enum.uniq(country_events))
      assert MapSet.disjoint?(MapSet.new(local), MapSet.new(state))
      assert MapSet.disjoint?(MapSet.new(state), MapSet.new(national))
      assert MapSet.disjoint?(MapSet.new(local), MapSet.new(national))
    end

    test "a matching legislative constituency counts as Local even outside the city",
         %{conn: conn} do
      district =
        insert(:political_district, level: 2, state: "TX", country: "US")

      user =
        insert(:user,
          state: "TX",
          city_name: "Austin",
          street_address: nil,
          country: "US",
          district_l1_id: district.id
        )

      conn =
        conn
        |> assign(:current_user, user)
        |> assign(:current_scope, %{user: user})

      _constituency =
        insert(:event,
          created_by: user.id,
          user: user,
          title: "Constituency Town Hall",
          city_name: "Round Rock",
          origin_state: "TX",
          origin_country: "US",
          origin_district_l1: to_string(district.id),
          target_scope: :state
        )

      response = conn |> get("/api/v1/events?scope=local") |> json_response(200)
      assert Enum.map(response["data"], & &1["title"]) == ["Constituency Town Hall"]

      state_response = conn |> get("/api/v1/events?scope=state") |> json_response(200)
      refute "Constituency Town Hall" in Enum.map(state_response["data"], & &1["title"])
    end
  end

  describe "show/2" do
    test "injects user RSVP state metadata", %{conn: conn, user: user} do
      event =
        insert(:event,
          created_by: user.id,
          user: user,
          organization: user,
          title: "Phoenix Framework Summit"
        )

      insert(:participant, event: event, user: user, status: "accepted")

      response = conn |> get(~p"/api/v1/events/#{event.id}") |> json_response(200)

      assert response["status"] == "success"
      assert response["data"]["id"] == event.id
      assert response["data"]["join_state"] == "accepted"
    end
  end

  describe "joined_events/2" do
    test "returns list of events joined by current user", %{conn: conn, user: user} do
      event = insert(:event, created_by: user.id, user: user)
      insert(:participant, event: event, user: user, status: "accepted")

      response = conn |> get(~p"/api/v1/events/joined") |> json_response(200)

      assert is_list(response["data"])
    end
  end

  describe "invite/2" do
    test "successfully invites a user to an event", %{conn: conn, user: user} do
      target_user = insert(:user)
      event = insert(:event, created_by: user.id, user: user, join_mode: "free")

      response =
        conn
        |> post(~p"/api/v1/events/#{event.id}/invite", %{"user_id" => target_user.id})
        |> json_response(200)

      assert response["status"] == "success"
      assert response["message"] =~ "Invitation sent successfully"
    end

    test "returns 403 forbidden if non-organizer invites to invite_only event", %{conn: conn} do
      other_user = insert(:user)
      target_user = insert(:user)

      event =
        insert(:event, created_by: other_user.id, user: other_user, join_mode: "invite_only")

      response =
        conn
        |> post(~p"/api/v1/events/#{event.id}/invite", %{"user_id" => target_user.id})
        |> json_response(403)

      assert response["error"] == "forbidden"
    end
  end

  describe "create/2" do
    test "successfully creates event", %{conn: conn} do
      params = %{
        "event" => %{
          "title" => "Legitimate Protests Rally",
          "description" => "A peaceful civic gathering.",
          "category" => "standard",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "location_name" => "Community Center Main Hall",
          "street" => "123 Civic Plaza",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
        }
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(201)
      assert response["status"] == "success"
      assert response["data"]["title"] == "Legitimate Protests Rally"
    end

    test "citizens cannot target national scope", %{conn: conn} do
      params = %{
        "event" => %{
          "title" => "Citizen National Attempt",
          "description" => "Should be rejected.",
          "category" => "standard",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "location_name" => "Community Center",
          "street" => "123 Civic Plaza",
          "target_scope" => "country",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
        }
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(422)
      assert response["errors"]["target_scope"]
    end

    test "citizens cannot target another state", %{conn: conn} do
      citizen =
        insert(:user, state: "TX", country: "US", type: :citizen)

      conn =
        conn
        |> assign(:current_user, citizen)
        |> assign(:current_scope, %{user: citizen})

      params = %{
        "event" => %{
          "title" => "Citizen Cross State Attempt",
          "description" => "Should be rejected.",
          "category" => "standard",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "location_name" => "Community Center",
          "street" => "123 Civic Plaza",
          "target_scope" => "state",
          "metadata" => %{"target_state" => "CA"},
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
        }
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(422)
      assert response["errors"]["target_scope"]
    end

    test "elevated civic roles can target national scope", %{conn: conn} do
      scholar =
        insert(:user, state: "TX", country: "US", type: :scholar)

      conn =
        conn
        |> assign(:current_user, scholar)
        |> assign(:current_scope, %{user: scholar})

      params = %{
        "event" => %{
          "title" => "Scholar National Briefing",
          "description" => "A nationwide civic briefing.",
          "category" => "standard",
          "participation_format" => "online_virtual",
          "join_mode" => "free",
          "location_name" => "Virtual Hall",
          "location_url" => "https://example.com/live",
          "target_scope" => "country",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
        }
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(201)
      assert response["data"]["target_scope"] == "national"
    end

    test "Other category without a custom label is rejected", %{conn: conn} do
      params = %{
        "event" => %{
          "title" => "Custom Category Missing",
          "description" => "Needs a label.",
          "category" => "other",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "location_name" => "Community Center",
          "street" => "123 Civic Plaza",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
        }
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(422)
      assert response["errors"]["category"]
    end

    test "Other category persists its custom label", %{conn: conn} do
      params = %{
        "event" => %{
          "title" => "Swap Meet",
          "description" => "A neighborhood swap meet.",
          "category" => "other",
          "metadata" => %{"custom_category" => "Swap Meet"},
          "participation_format" => "in_person",
          "join_mode" => "free",
          "location_name" => "Community Center",
          "street" => "123 Civic Plaza",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
        }
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(201)
      assert response["data"]["custom_category"] == "Swap Meet"
    end

    test "successfully creates event from frontend flat payload with format, date, time, capacity, and image",
         %{conn: conn} do
      params = %{
        "title" => "Austin Tech Collaborative",
        "description" => "Building decentralized tech for community resilience.",
        "format" => "In-Person",
        "category" => "Technology",
        "date" => "Dec 20, 2026",
        "time" => "14:00 - 17:00",
        "location" => "Austin Public Library, 710 W Cesar Chavez St",
        "capacity" => 150,
        "image" => "https://example.com/cover.jpg"
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(201)
      assert response["status"] == "success"
      data = response["data"]
      assert data["title"] == "Austin Tech Collaborative"
      assert data["category"] == "Technology"
      assert data["format"] == "In-Person"
      assert data["participation_format"] == "in_person"
      assert data["capacity"] == 150
      assert data["image"] == "https://example.com/cover.jpg"
      assert data["location_name"] == "Austin Public Library, 710 W Cesar Chavez St"
      assert data["start_time"] != nil
    end

    test "returns 422 when end time is before start time", %{conn: conn} do
      now = DateTime.utc_now() |> DateTime.add(86400, :second)

      params = %{
        "title" => "Invalid Event Times",
        "description" => "Test description for timing validation.",
        "category" => "Technology",
        "participation_format" => "in_person",
        "location" => "100 Congress Ave",
        "start_time" => now |> DateTime.add(7200, :second) |> DateTime.to_iso8601(),
        "end_time" => now |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(422)
      assert response["errors"]["end_time"] != nil
    end

    test "returns 422 when end time or date is in the past", %{conn: conn} do
      past = DateTime.utc_now() |> DateTime.add(-86400, :second)

      params = %{
        "title" => "Past Event",
        "description" => "Test description for past date validation.",
        "category" => "Technology",
        "participation_format" => "in_person",
        "location" => "100 Congress Ave",
        "start_time" => past |> DateTime.add(-3600, :second) |> DateTime.to_iso8601(),
        "end_time" => past |> DateTime.to_iso8601()
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(422)
      assert response["errors"]["end_time"] != nil
    end

    test "returns 422 on first hard-ban strike", %{conn: conn} do
      banned_word = insert_hard_keyword()

      params = %{
        "event" => %{
          "title" => "Malicious Attempt #{banned_word}",
          "description" => "contains #{banned_word}",
          "category" => "standard",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601()
        }
      }

      response = conn |> post(~p"/api/v1/events", params) |> json_response(422)

      assert response["error"] == "Your post contains prohibited language."
    end
  end

  defp insert_hard_keyword do
    word = "blocked_event_#{System.unique_integer([:positive])}"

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

  describe "update/2" do
    setup %{user: user} do
      # Pre-seed an event owned by our authenticated test user
      start_time = DateTime.utc_now() |> DateTime.add(1800, :second)

      event =
        insert(:event,
          created_by: user.id,
          user: user,
          organization: user,
          title: "Original Title",
          start_time: start_time,
          end_time: DateTime.add(start_time, 3600, :second),
          location_name: "Community Center Main Hall",
          street: "123 Civic Plaza",
          event_status: "published"
        )

      {:ok, event: event}
    end

    test "successfully updates event", %{
      conn: conn,
      event: event
    } do
      params = %{
        "event" => %{
          "title" => "Updated Legitimate Title",
          "description" => "An updated peaceful community gathering.",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(3600, :second) |> DateTime.to_iso8601(),
          "location_name" => "Community Center Main Hall",
          "street" => "123 Civic Plaza"
        }
      }

      response = conn |> put(~p"/api/v1/events/#{event.id}", params) |> json_response(200)
      assert response["status"] == "success"
      assert response["data"]["title"] == "Updated Legitimate Title"
    end

    test "returns 403 forbidden if a user attempts to update someone else's event", %{conn: conn} do
      # Create an event owned by a completely different user
      other_user = insert(:user)
      other_event = insert(:event, created_by: other_user.id, user: other_user)

      params = %{
        "event" => %{
          "title" => "Malicious Hijack Attempt"
        }
      }

      response = conn |> put(~p"/api/v1/events/#{other_event.id}", params) |> json_response(403)
      assert response["error"] == "You are not authorized to edit this event."
    end

    test "returns 422 unprocessable entity on the first hard-ban strike inside edits", %{
      conn: conn,
      event: event
    } do
      banned_word = insert_hard_keyword()

      params = %{
        "event" => %{
          "title" => "Malicious Edit #{banned_word}"
        }
      }

      response = conn |> put(~p"/api/v1/events/#{event.id}", params) |> json_response(422)
      assert response["error"] == "Your edits contain prohibited language."
    end

    test "allows the owner to update event details with flat params and patch verb", %{
      conn: conn,
      event: event
    } do
      params = %{
        "title" => "Patched Event Title",
        "category" => "Technology"
      }

      response = conn |> patch(~p"/api/v1/events/#{event.id}", params) |> json_response(200)

      assert response["status"] == "success"
      assert response["data"]["title"] == "Patched Event Title"
      assert response["data"]["category"] == "Technology"
      assert response["data"]["created_by"] == event.created_by
    end

    test "allows admin to update an event owned by another user", %{conn: conn} do
      admin_user = insert(:user, is_admin: true)

      admin_conn =
        conn
        |> assign(:current_user, admin_user)
        |> assign(:current_scope, %{user: admin_user})

      other_user = insert(:user)
      start_time = DateTime.utc_now() |> DateTime.add(1800, :second)

      other_event =
        insert(:event,
          created_by: other_user.id,
          user: other_user,
          title: "Before Admin",
          start_time: start_time,
          end_time: DateTime.add(start_time, 3600, :second),
          location_name: "Civic Center",
          street: "456 Civic Blvd"
        )

      params = %{"title" => "Admin Supervised Event"}

      response =
        admin_conn
        |> put(~p"/api/v1/events/#{other_event.id}", params)
        |> json_response(200)

      assert response["status"] == "success"
      assert response["data"]["title"] == "Admin Supervised Event"
    end

    test "returns 404 if event does not exist", %{conn: conn} do
      response =
        conn
        |> put(~p"/api/v1/events/999999999", %{"title" => "Ghost Event"})
        |> json_response(404)

      assert response["error"] == "Event not found."
    end
  end

  describe "delete/2" do
    test "successfully cancels an event if the requester is the original owner", %{
      conn: conn,
      user: user
    } do
      event = insert(:event, created_by: user.id, user: user)

      response = conn |> delete(~p"/api/v1/events/#{event.id}") |> json_response(200)

      assert response["status"] == "success"
      assert response["message"] =~ "successfully deleted"
    end

    test "returns 403 forbidden if a user attempts to delete an event they do not own", %{
      conn: conn
    } do
      other_user = insert(:user)
      other_event = insert(:event, created_by: other_user.id, user: other_user)

      response = conn |> delete(~p"/api/v1/events/#{other_event.id}") |> json_response(403)

      assert response["error"] == "unauthorized"
      assert response["message"] =~ "You don't own this event"
    end
  end

  describe "nearby/2" do
    test "GET /api/v1/events/nearby returns 401 for unauthenticated requests" do
      conn = build_conn() |> get(~p"/api/v1/events/nearby")
      assert conn.status == 401
    end

    test "returns nearby published events within given radius", %{conn: conn, user: user} do
      # User location in Austin: lat: 30.2672, lng: -97.7431
      {:ok, user} =
        Repo.update(
          Ecto.Changeset.change(user, %{
            location: "POINT(-97.7431 30.2672)"
          })
        )

      conn =
        conn
        |> assign(:current_user, user)
        |> assign(:current_scope, %{user: user})

      # Event 1: In Austin (~0 miles away)
      austin_event =
        insert(:event,
          title: "Austin Town Hall",
          latitude: 30.2672,
          longitude: -97.7431,
          location: %Geo.Point{coordinates: {-97.7431, 30.2672}, srid: 4326},
          event_status: "published",
          user: user
        )

      # Event 2: In Round Rock (~15 miles away: 30.5083, -97.6789)
      round_rock_event =
        insert(:event,
          title: "Round Rock Community Meet",
          latitude: 30.5083,
          longitude: -97.6789,
          location: %Geo.Point{coordinates: {-97.6789, 30.5083}, srid: 4326},
          event_status: "published"
        )

      # Event 3: In Dallas (~195 miles away: 32.7767, -96.7970)
      dallas_event =
        insert(:event,
          title: "Dallas Rally",
          latitude: 32.7767,
          longitude: -96.7970,
          location: %Geo.Point{coordinates: {-96.7970, 32.7767}, srid: 4326},
          event_status: "published"
        )

      # 1. Radius: 5 miles -> only Austin event
      res5 = conn |> get(~p"/api/v1/events/nearby?radius=5") |> json_response(200)
      ids5 = Enum.map(res5["data"], & &1["id"])
      assert austin_event.id in ids5
      refute round_rock_event.id in ids5
      refute dallas_event.id in ids5

      # 2. Radius: 25 miles -> Austin & Round Rock events, Dallas excluded
      res25 = conn |> get(~p"/api/v1/events/nearby?radius=25") |> json_response(200)
      ids25 = Enum.map(res25["data"], & &1["id"])
      assert austin_event.id in ids25
      assert round_rock_event.id in ids25
      refute dallas_event.id in ids25

      # 3. Radius: 250 miles -> all events included
      res250 = conn |> get(~p"/api/v1/events/nearby?radius=250") |> json_response(200)
      ids250 = Enum.map(res250["data"], & &1["id"])
      assert austin_event.id in ids250
      assert round_rock_event.id in ids250
      assert dallas_event.id in ids250

      # 4. Explicit coordinates passed in query params
      res_coords =
        conn
        |> get(~p"/api/v1/events/nearby?lat=30.5083&lng=-97.6789&radius=10")
        |> json_response(200)

      ids_coords = Enum.map(res_coords["data"], & &1["id"])
      assert round_rock_event.id in ids_coords
      refute dallas_event.id in ids_coords
    end

    test "uses user's stored fuzzy coordinates when no parameters are provided", %{conn: conn} do
      fuzzy_user = insert(:user, location: "POINT(-97.74 30.27)")

      event =
        insert(:event,
          title: "Austin Downtown Meetup",
          latitude: 30.2672,
          longitude: -97.7431,
          location: %Geo.Point{coordinates: {-97.7431, 30.2672}, srid: 4326},
          event_status: "published"
        )

      conn =
        conn
        |> assign(:current_user, fuzzy_user)
        |> assign(:current_scope, %{user: fuzzy_user})

      response = conn |> get(~p"/api/v1/events/nearby") |> json_response(200)
      ids = Enum.map(response["data"], & &1["id"])
      assert event.id in ids
    end
  end

  describe "POST /api/v1/events/filter_by_date" do
    test "filters and orders events by distance ascending", %{conn: conn} do
      user = insert(:user, location: "POINT(-97.7431 30.2672)")

      austin_event =
        insert(:event,
          title: "Austin Event Filter",
          latitude: 30.2660,
          longitude: -97.7440,
          location: %Geo.Point{coordinates: {-97.7440, 30.2660}, srid: 4326},
          event_status: "published",
          user: user
        )

      round_rock_event =
        insert(:event,
          title: "Round Rock Event Filter",
          latitude: 30.5083,
          longitude: -97.6789,
          location: %Geo.Point{coordinates: {-97.6789, 30.5083}, srid: 4326},
          event_status: "published",
          user: user
        )

      san_antonio_event =
        insert(:event,
          title: "San Antonio Event Filter",
          latitude: 29.4260,
          longitude: -98.4861,
          location: %Geo.Point{coordinates: {-98.4861, 29.4260}, srid: 4326},
          event_status: "published",
          user: user
        )

      conn =
        conn
        |> assign(:current_user, user)
        |> assign(:current_scope, %{user: user})

      # 5 miles -> only Austin
      res_5 =
        conn
        |> post(~p"/api/v1/events/filter_by_date", %{
          "distance" => "5",
          "latitude" => 30.2672,
          "longitude" => -97.7431
        })
        |> json_response(200)

      ids_5 = Enum.map(res_5["data"], & &1["id"])
      assert austin_event.id in ids_5
      refute round_rock_event.id in ids_5
      refute san_antonio_event.id in ids_5

      # 25 miles -> Austin and Round Rock, ordered by distance ascending
      res_25 =
        conn
        |> post(~p"/api/v1/events/filter_by_date", %{
          "distance" => "25",
          "latitude" => 30.2672,
          "longitude" => -97.7431
        })
        |> json_response(200)

      ids_25 = Enum.map(res_25["data"], & &1["id"])
      assert ids_25 == [austin_event.id, round_rock_event.id]
      refute san_antonio_event.id in ids_25

      # 100 miles -> Austin, Round Rock, San Antonio ordered by distance ascending
      res_100 =
        conn
        |> post(~p"/api/v1/events/filter_by_date", %{
          "distance" => "100",
          "latitude" => 30.2672,
          "longitude" => -97.7431
        })
        |> json_response(200)

      ids_100 = Enum.map(res_100["data"], & &1["id"])
      assert ids_100 == [austin_event.id, round_rock_event.id, san_antonio_event.id]
    end
  end
end
