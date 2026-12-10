defmodule KollectiveWeb.ActionControllerTest do
  use KollectiveWeb.ConnCase, async: true

  import Kollective.Factory

  describe "unauthenticated action endpoints" do
    test "GET /api/v1/actions returns 401", %{conn: conn} do
      conn = get(conn, ~p"/api/v1/actions")
      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end

    test "POST /api/v1/actions returns 401", %{conn: conn} do
      conn = post(conn, ~p"/api/v1/actions", %{})
      assert conn.status == 401
      assert json_response(conn, 401)["message"] =~ "must log in"
    end
  end

  describe "authenticated action endpoints" do
    setup :authenticate_user

    test "GET /api/v1/actions lists collective actions filtered by scope and category", %{
      conn: conn,
      user: user
    } do
      city = insert(:city)

      user =
        user
        |> Ecto.Changeset.change(%{
          city_id: city.id,
          street_address: "100 Congress Ave",
          city_name: "Austin"
        })
        |> Kollective.Repo.update!()

      conn = assign(conn, :current_user, user)

      # Insert events with collective action categories
      event1 =
        insert(:event,
          user: user,
          category: "protest",
          target_scope: :local,
          origin_city: city,
          origin_city_id: city.id,
          timezone: "UTC",
          event_status: "published",
          title: "March for climate change",
          start_time: DateTime.utc_now()
        )

      event2 =
        insert(:event,
          user: user,
          category: "rally",
          target_scope: :local,
          origin_city: city,
          origin_city_id: city.id,
          timezone: "UTC",
          event_status: "published",
          title: "Local candidate rally",
          start_time: DateTime.utc_now()
        )

      # Standard informational event (should NOT be returned in list_collective_actions)
      _event3 =
        insert(:event,
          user: user,
          category: "standard",
          target_scope: :local,
          origin_city: city,
          origin_city_id: city.id,
          timezone: "UTC",
          event_status: "published",
          title: "Standard board meeting",
          start_time: DateTime.utc_now()
        )

      response =
        conn
        |> get(~p"/api/v1/actions", %{"category" => "protest", "scope" => "local"})
        |> json_response(200)

      assert response["status"] == "success"
      assert is_list(response["data"])
      assert length(response["data"]) == 1
      assert hd(response["data"])["id"] == to_string(event1.id)

      response_all =
        conn
        |> get(~p"/api/v1/actions", %{"category" => "all", "scope" => "local"})
        |> json_response(200)

      ids = Enum.map(response_all["data"], & &1["id"])
      assert to_string(event1.id) in ids
      assert to_string(event2.id) in ids
    end

    test "GET /api/v1/actions?mine=true&upcoming=true returns only the user's current/future campaigns",
         %{conn: conn, user: user} do
      now = DateTime.utc_now()

      my_future =
        insert(:event,
          user: user,
          created_by: user.id,
          category: "protest",
          event_status: "published",
          title: "My Upcoming Campaign",
          start_time: DateTime.add(now, 86_400, :second),
          end_time: DateTime.add(now, 172_800, :second)
        )

      _my_past =
        insert(:event,
          user: user,
          created_by: user.id,
          category: "rally",
          event_status: "published",
          title: "My Ended Campaign",
          start_time: DateTime.add(now, -172_800, :second),
          end_time: DateTime.add(now, -86_400, :second)
        )

      other_user = insert(:user)

      _other_future =
        insert(:event,
          user: other_user,
          created_by: other_user.id,
          category: "town_hall",
          event_status: "published",
          title: "Someone Else's Campaign",
          start_time: DateTime.add(now, 86_400, :second),
          end_time: DateTime.add(now, 172_800, :second)
        )

      response =
        conn
        |> get(~p"/api/v1/actions", %{
          "mine" => "true",
          "upcoming" => "true",
          "identity" => "personal"
        })
        |> json_response(200)

      ids = Enum.map(response["data"], & &1["id"])

      assert ids == [to_string(my_future.id)]
      refute "Someone Else's Campaign" in Enum.map(response["data"], & &1["title"])
      refute "My Ended Campaign" in Enum.map(response["data"], & &1["title"])
    end

    test "GET /api/v1/actions?mine=true accepts an approved organization identity and rejects others",
         %{conn: conn, user: user} do
      now = DateTime.utc_now()

      org =
        insert(:user,
          type: :organization,
          username: "campaign_org_#{System.unique_integer([:positive])}"
        )

      {:ok, _membership} =
        Kollective.Repo.insert(%Kollective.Accounts.OrganizationMembership{
          user_id: user.id,
          organization_id: org.id,
          role: :admin,
          status: :approved
        })

      org_campaign =
        insert(:event,
          user: user,
          created_by: user.id,
          organization: org,
          organization_id: org.id,
          category: "meeting",
          event_status: "published",
          title: "Org Strategy Call",
          start_time: DateTime.add(now, 86_400, :second),
          end_time: DateTime.add(now, 172_800, :second)
        )

      response =
        conn
        |> get(~p"/api/v1/actions", %{
          "mine" => "true",
          "upcoming" => "true",
          "identity" => to_string(org.id)
        })
        |> json_response(200)

      assert to_string(org_campaign.id) in Enum.map(response["data"], & &1["id"])

      other_org =
        insert(:user,
          type: :organization,
          username: "other_campaign_org_#{System.unique_integer([:positive])}"
        )

      forbidden =
        conn
        |> get(~p"/api/v1/actions", %{
          "mine" => "true",
          "upcoming" => "true",
          "identity" => to_string(other_org.id)
        })

      assert forbidden.status == 403
    end

    test "POST /api/v1/actions successfully launches a new grassroots action", %{
      conn: conn,
      user: _user
    } do
      params = %{
        "event" => %{
          "title" => "Rally for Civic Awareness",
          "description" => "Let us coordinate and raise awareness.",
          "category" => "protest",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "location_name" => "Main Plaza Town Hall Square",
          "street" => "789 Plaza St",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(7200, :second) |> DateTime.to_iso8601()
        }
      }

      response =
        conn
        |> post(~p"/api/v1/actions", params)
        |> json_response(201)

      assert response["status"] == "success"
      assert response["message"] =~ "Grassroots action successfully initiated"
      assert response["data"]["name"] == "Rally for Civic Awareness"
      assert response["data"]["category"] == "protest"
    end

    test "POST /api/v1/actions rejects national targeting for citizens", %{conn: conn} do
      params = %{
        "event" => %{
          "title" => "Citizen National Campaign",
          "description" => "Should be rejected.",
          "category" => "protest",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "location_name" => "Main Plaza",
          "street" => "789 Plaza St",
          "target_scope" => "country",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(7200, :second) |> DateTime.to_iso8601()
        }
      }

      response =
        conn
        |> post(~p"/api/v1/actions", params)
        |> json_response(422)

      assert response["errors"]["target_scope"]
    end

    test "POST /api/v1/actions allows creating an online action without physical venue or address",
         %{
           conn: conn
         } do
      params = %{
        "action" => %{
          "title" => "Digital Privacy Coalition Strategy Call",
          "description" => "Coordinate decentralized digital security efforts across states.",
          "category" => "meeting",
          "participation_format" => "online_virtual",
          "join_mode" => "free",
          "meetingLink" => "https://kollective.social/stream/digital-privacy",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(7200, :second) |> DateTime.to_iso8601()
        }
      }

      response =
        conn
        |> post(~p"/api/v1/actions", params)
        |> json_response(201)

      assert response["status"] == "success"
      assert response["data"]["name"] == "Digital Privacy Coalition Strategy Call"
      assert response["data"]["type"] == "Meeting"
      assert response["data"]["meetingLink"] == "https://kollective.social/stream/digital-privacy"
      assert response["data"]["address"] == nil
    end

    test "POST /api/v1/actions fails validation when creating an in-person action without venue or address",
         %{
           conn: conn
         } do
      params = %{
        "action" => %{
          "title" => "Direct Action In-Person Gathering",
          "description" => "Assembling for community justice.",
          "category" => "protest",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(7200, :second) |> DateTime.to_iso8601()
        }
      }

      response =
        conn
        |> post(~p"/api/v1/actions", params)
        |> json_response(422)

      assert Map.has_key?(response, "errors")

      assert Map.has_key?(response["errors"], "location_name") or
               Map.has_key?(response["errors"], "street")
    end

    test "GET /api/v1/actions applies the unified local/state/national tiers",
         %{
           conn: conn,
           user: user
         } do
      # Austin resident with a real street address and city.
      user =
        user
        |> Ecto.Changeset.change(%{
          state: "TX",
          country: "US",
          city_id: nil,
          city_name: "Austin",
          street_address: "100 Congress Ave"
        })
        |> Kollective.Repo.update!()

      conn = assign(conn, :current_user, user)

      # Action 1: Austin, TX (same city + state → Local)
      local_action =
        insert(:event,
          user: user,
          category: "protest",
          target_scope: :local,
          title: "Austin Housing Rights Rally",
          event_status: "published",
          city_name: "Austin",
          origin_state: "TX",
          origin_country: "US",
          timezone: "UTC",
          start_time: DateTime.utc_now() |> DateTime.add(86400, :second)
        )

      # Action 2: San Antonio, TX (same state, other city → State)
      state_action =
        insert(:event,
          user: user,
          category: "rally",
          target_scope: :state,
          title: "San Antonio Workers Assembly",
          event_status: "published",
          city_name: "San Antonio",
          origin_state: "TX",
          origin_country: "US",
          timezone: "UTC",
          start_time: DateTime.utc_now() |> DateTime.add(86400 * 2, :second)
        )

      # Action 3: San Francisco, CA (other state → National)
      country_action =
        insert(:event,
          user: user,
          category: "town_hall",
          target_scope: :country,
          title: "Pacific Coastal Ecology Forum",
          event_status: "published",
          city_name: "San Francisco",
          origin_state: "CA",
          origin_country: "US",
          timezone: "UTC",
          start_time: DateTime.utc_now() |> DateTime.add(86400 * 3, :second)
        )

      # 1. Local scope: only the Austin action
      local_resp =
        conn
        |> get(~p"/api/v1/actions", %{"scope" => "local"})
        |> json_response(200)

      local_ids = Enum.map(local_resp["data"], & &1["id"])
      assert to_string(local_action.id) in local_ids
      refute to_string(state_action.id) in local_ids
      refute to_string(country_action.id) in local_ids

      # 2. State scope: rest of Texas (excludes Local, excludes CA)
      state_resp =
        conn
        |> get(~p"/api/v1/actions", %{"scope" => "state"})
        |> json_response(200)

      state_ids = Enum.map(state_resp["data"], & &1["id"])
      refute to_string(local_action.id) in state_ids
      assert to_string(state_action.id) in state_ids
      refute to_string(country_action.id) in state_ids

      # 3. National scope: other states only (CA), excluding the user's own state
      national_resp =
        conn
        |> get(~p"/api/v1/actions", %{"scope" => "national"})
        |> json_response(200)

      national_ids = Enum.map(national_resp["data"], & &1["id"])
      refute to_string(local_action.id) in national_ids
      refute to_string(state_action.id) in national_ids
      assert to_string(country_action.id) in national_ids

      # 4. All scope: every domestic action
      all_resp =
        conn
        |> get(~p"/api/v1/actions", %{"scope" => "all"})
        |> json_response(200)

      all_ids = Enum.map(all_resp["data"], & &1["id"])
      assert to_string(local_action.id) in all_ids
      assert to_string(state_action.id) in all_ids
      assert to_string(country_action.id) in all_ids
    end

    test "GET /api/v1/actions/:id returns action details", %{conn: conn, user: user} do
      action =
        insert(:event,
          user: user,
          category: "protest",
          target_scope: :local,
          timezone: "UTC",
          event_status: "published",
          title: "Public Rally for Climate",
          description: "Full description of the climate rally.",
          location_name: "Capitol Grounds",
          street: "1100 Congress Ave",
          start_time: DateTime.utc_now()
        )

      response =
        conn
        |> get(~p"/api/v1/actions/#{action.id}")
        |> json_response(200)

      assert response["status"] == "success"
      assert response["data"]["id"] == to_string(action.id)
      assert response["data"]["title"] == "Public Rally for Climate"
      assert response["data"]["description"] == "Full description of the climate rally."
      assert response["data"]["rsvp"] == "None"
    end

    test "POST /api/v1/actions/:id/rsvp toggles Attend and Interested states", %{
      conn: conn,
      user: user
    } do
      action =
        insert(:event,
          user: user,
          category: "town_hall",
          target_scope: :local,
          timezone: "UTC",
          event_status: "published",
          title: "Community Town Hall",
          start_time: DateTime.utc_now()
        )

      # 1. Attend action
      resp_attend =
        conn
        |> post(~p"/api/v1/actions/#{action.id}/rsvp", %{"status" => "Attending"})
        |> json_response(200)

      assert resp_attend["status"] == "success"
      assert resp_attend["isAttending"] == true
      assert resp_attend["rsvp"] == "Attending"

      # 2. Check GET /actions shows updated user_rsvp_status
      get_resp =
        conn
        |> get(~p"/api/v1/actions", %{"scope" => "all"})
        |> json_response(200)

      action_in_list = Enum.find(get_resp["data"], &(&1["id"] == to_string(action.id)))
      assert action_in_list["rsvp"] == "Attending"
      assert action_in_list["user_rsvp_status"] == "Attending"

      # 3. Switch to Interested
      resp_interest =
        conn
        |> post(~p"/api/v1/actions/#{action.id}/rsvp", %{"status" => "Interested"})
        |> json_response(200)

      assert resp_interest["status"] == "success"
      assert resp_interest["isInterested"] == true
      assert resp_interest["isAttending"] == false
      assert resp_interest["rsvp"] == "Interested"

      # 4. Remove RSVP (None)
      resp_remove =
        conn
        |> post(~p"/api/v1/actions/#{action.id}/rsvp", %{"status" => "None"})
        |> json_response(200)

      assert resp_remove["status"] == "success"
      assert resp_remove["code"] == "removed"
      assert resp_remove["isAttending"] == false
      assert resp_remove["isInterested"] == false
      assert resp_remove["rsvp"] == "None"
    end

    test "POST /api/v1/actions persists and serializes issue campaign metadata", %{
      conn: conn
    } do
      params = %{
        "action" => %{
          "title" => "Restore Eastside Bus Funding",
          "description" =>
            "The Eastside bus line was cut in the last budget. Riders deserve reliable transit.",
          "category" => "protest",
          "participation_format" => "in_person",
          "join_mode" => "free",
          "location_name" => "City Hall Plaza",
          "street" => "301 W 2nd St",
          "target_scope" => "local",
          "start_time" =>
            DateTime.utc_now() |> DateTime.add(7200, :second) |> DateTime.to_iso8601(),
          "issue_category" => "Infrastructure & Transit",
          "supporter_goal" => 500,
          "demand" => "Restore FY27 funding for the Eastside bus line.",
          "target_official" => "City Council Transportation Committee",
          "civic_discussion" => true,
          "metadata" => %{
            "issue_category" => "Infrastructure & Transit",
            "supporter_goal" => 500,
            "demand" => "Restore FY27 funding for the Eastside bus line.",
            "target_official" => "City Council Transportation Committee",
            "civic_discussion" => true
          }
        }
      }

      response =
        conn
        |> post(~p"/api/v1/actions", params)
        |> json_response(201)

      data = response["data"]
      assert data["issue_category"] == "Infrastructure & Transit"
      assert data["supporter_goal"] == 500
      assert data["demand"] == "Restore FY27 funding for the Eastside bus line."
      assert data["target_official"] == "City Council Transportation Committee"
      assert data["civic_discussion"] == true
      assert data["metadata"]["campaign_id"] == nil
    end

    test "POST /api/v1/actions/:id/rsvp tolerates repeated supporter joins without duplicate rows",
         %{
           conn: conn,
           user: user
         } do
      action =
        insert(:event,
          user: user,
          category: "rally",
          target_scope: :local,
          timezone: "UTC",
          event_status: "published",
          title: "Idempotent Support Rally",
          start_time: DateTime.utc_now()
        )

      statuses =
        for _ <- 1..3 do
          response =
            conn
            |> post(~p"/api/v1/actions/#{action.id}/rsvp", %{"status" => "Attending"})
            |> json_response(200)

          assert response["status"] == "success"
          response["rsvp"]
        end

      # Toggling the same status removes it, then re-joining succeeds again.
      assert statuses == ["Attending", "None", "Attending"]

      participant =
        Kollective.Repo.get_by(Kollective.Events.Participant,
          event_id: action.id,
          user_id: user.id
        )

      assert participant.status == "accepted"
    end

    test "POST /api/v1/actions/:id/rsvp blocks organization non-admins with 403 and permits admins",
         %{
           conn: _conn,
           user: user
         } do
      action =
        insert(:event,
          user: user,
          category: "protest",
          target_scope: :local,
          event_status: "published",
          title: "Protest Action",
          start_time: DateTime.utc_now()
        )

      org =
        insert(:user,
          type: :organization,
          username: "clean_org_#{System.unique_integer([:positive])}"
        )

      # 1. Non-admin member (contributor)
      non_admin = insert(:user, username: "non_admin_#{System.unique_integer([:positive])}")

      {:ok, _membership} =
        Kollective.Repo.insert(%Kollective.Accounts.OrganizationMembership{
          user_id: non_admin.id,
          organization_id: org.id,
          role: :contributor,
          status: :approved
        })

      non_admin_token =
        Kollective.Accounts.Accounts.generate_organization_session_token(non_admin, org.id)

      resp_non_admin =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{non_admin_token}")
        |> post(~p"/api/v1/actions/#{action.id}/rsvp", %{"status" => "Attending"})

      assert resp_non_admin.status == 403
      json = json_response(resp_non_admin, 403)
      assert json["error"] == "forbidden"
      assert json["message"] =~ "Only administrators can perform social actions"

      # 2. Admin member
      {:ok, _admin_membership} =
        Kollective.Repo.insert(%Kollective.Accounts.OrganizationMembership{
          user_id: user.id,
          organization_id: org.id,
          role: :admin,
          status: :approved
        })

      admin_token = Kollective.Accounts.Accounts.generate_organization_session_token(user, org.id)

      resp_admin =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> put_req_header("authorization", "Bearer #{admin_token}")
        |> post(~p"/api/v1/actions/#{action.id}/rsvp", %{"status" => "Attending"})

      assert resp_admin.status == 200
      admin_json = json_response(resp_admin, 200)
      assert admin_json["status"] == "success"
    end
  end
end
