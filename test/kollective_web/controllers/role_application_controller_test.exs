defmodule KollectiveWeb.Verification.RoleApplicationControllerTest do
  use KollectiveWeb.ConnCase, async: false

  import Kollective.Factory

  alias Kollective.Accounts.User
  alias Kollective.Repo
  alias Kollective.Verification

  @valid_attrs %{
    "requested_role" => "scholar",
    "credentials_data" => %{"affiliation" => "University of Texas at Austin"},
    "reference_links" => ["https://orcid.org/0000-0002-1825-0001"],
    "document_urls" => ["https://cdn.example.com/faculty-letter.pdf"]
  }

  describe "POST /api/v1/verifications/role-applications" do
    setup :authenticate_user

    test "creates a pending application without changing the active badge", %{
      conn: conn,
      user: user
    } do
      response =
        conn
        |> post(~p"/api/v1/verifications/role-applications", %{"application" => @valid_attrs})
        |> json_response(201)

      assert response["status"] == "success"
      assert response["data"]["status"] == "pending"
      assert response["data"]["requested_role"] == "scholar"

      assert response["data"]["credentials_data"]["affiliation"] ==
               "University of Texas at Austin"

      assert response["data"]["reference_links"] == @valid_attrs["reference_links"]
      assert response["data"]["document_urls"] == @valid_attrs["document_urls"]
      assert length(Verification.list_for_user(user.id)) == 1

      refreshed = Repo.get!(User, user.id)
      refute refreshed.badge_type == "Scholar"
      refute refreshed.type == :scholar
    end

    test "rejects an application without supporting links and documents", %{conn: conn} do
      response =
        conn
        |> post(~p"/api/v1/verifications/role-applications", %{
          "application" => %{
            "requested_role" => "journalist",
            "credentials_data" => %{"affiliation" => "Freelance desk"}
          }
        })
        |> json_response(422)

      assert response["errors"] || response["message"]
    end
  end

  describe "POST /api/v1/verifications/citizen" do
    setup :authenticate_user

    test "activates citizen role immediately", %{conn: conn, user: user} do
      {:ok, elevated} =
        user
        |> Ecto.Changeset.change(type: :scholar, badge_type: "Scholar")
        |> Repo.update()

      response =
        conn
        |> post(~p"/api/v1/verifications/citizen")
        |> json_response(200)

      assert response["status"] == "success"
      assert response["data"]["type"] == "citizen"
      assert response["data"]["badge_type"] == "ClassicBlue"

      refreshed = Repo.get!(User, elevated.id)
      assert refreshed.type == :citizen
      assert refreshed.badge_type == "ClassicBlue"
    end
  end

  describe "admin role verification decisions" do
    setup do
      applicant = insert(:user)
      admin = insert(:user, role: :admin, is_admin: true)

      {:ok, application} = Verification.create_application(applicant, @valid_attrs)

      conn =
        build_conn()
        |> put_req_header("accept", "application/json")
        |> assign(:current_user, admin)
        |> assign(:user, admin)
        |> assign(:is_authenticated, true)

      %{conn: conn, admin: admin, applicant: applicant, application: application}
    end

    test "GET /api/v1/admin/role-verifications lists pending applications", %{
      conn: conn,
      application: application
    } do
      response =
        conn
        |> get(~p"/api/v1/admin/role-verifications", %{"status" => "pending"})
        |> json_response(200)

      assert Enum.any?(response["data"], fn item -> item["id"] == to_string(application.id) end)
    end

    test "POST decide approve grants the verified badge", %{
      conn: conn,
      applicant: applicant,
      application: application
    } do
      response =
        conn
        |> post(~p"/api/v1/admin/role-verifications/#{application.id}/decide", %{
          "decision" => "approve",
          "notes" => "ORCID and faculty letter verified."
        })
        |> json_response(200)

      assert response["data"]["status"] == "approved"
      assert response["data"]["admin_notes"] == "ORCID and faculty letter verified."

      refreshed = Repo.get!(User, applicant.id)
      assert refreshed.type == :scholar
      assert refreshed.badge_type == "Scholar"
    end

    test "POST decide needs_revision keeps the active badge unchanged", %{
      conn: conn,
      applicant: applicant,
      application: application
    } do
      original = Repo.get!(User, applicant.id)

      response =
        conn
        |> post(~p"/api/v1/admin/role-verifications/#{application.id}/decide", %{
          "decision" => "needs_revision",
          "notes" => "Please upload a clearer institutional letter."
        })
        |> json_response(200)

      assert response["data"]["status"] == "needs_revision"
      assert response["data"]["admin_notes"] == "Please upload a clearer institutional letter."

      refreshed = Repo.get!(User, applicant.id)
      assert refreshed.type == original.type
      assert refreshed.badge_type == original.badge_type
    end
  end
end
