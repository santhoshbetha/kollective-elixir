defmodule KollectiveWeb.Verification.RoleApplicationController do
  use KollectiveWeb, :controller

  alias Kollective.Verification
  alias KollectiveWeb.{ChangesetJSON, VerificationJSON}

  # GET /api/v1/verifications/role-applications
  def index(conn, _params) do
    applications = Verification.list_for_user(conn.assigns.current_user.id)

    conn
    |> put_status(:ok)
    |> json(%{
      status: "success",
      data: VerificationJSON.index(applications)
    })
  end

  # POST /api/v1/verifications/role-applications
  def create(conn, params) do
    attrs = params["application"] || params

    case Verification.create_application(conn.assigns.current_user, attrs) do
      {:ok, application} ->
        conn
        |> put_status(:created)
        |> json(%{
          status: "success",
          message:
            "Your role verification application has been submitted for admin review. Your current badge is unchanged until approval.",
          data: VerificationJSON.data(application)
        })

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(ChangesetJSON.error(%{changeset: changeset}))

      {:error, reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{
          status: "error",
          error: "verification_submission_failed",
          message: to_string(reason)
        })
    end
  end

  # POST /api/v1/verifications/citizen
  # Citizen / Worker needs no document review; selecting it clears any elevated
  # role badge back to the standard blue citizen identity.
  def citizen(conn, _params) do
    case Verification.set_citizen_role(conn.assigns.current_user) do
      {:ok, user} ->
        conn
        |> put_status(:ok)
        |> json(%{
          status: "success",
          message: "Citizen / Worker role activated.",
          data: %{
            id: to_string(user.id),
            type: to_string(user.type),
            badge_type: user.badge_type
          }
        })

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(ChangesetJSON.error(%{changeset: changeset}))
    end
  end
end
