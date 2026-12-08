defmodule KollectiveWeb.Admin.RoleVerificationController do
  use KollectiveWeb, :controller

  alias Kollective.Verification
  alias KollectiveWeb.{ChangesetJSON, VerificationJSON}

  # GET /api/v1/admin/role-verifications?status=pending
  def index(conn, params) do
    applications = Verification.list_applications(Map.get(params, "status"))

    conn
    |> put_status(:ok)
    |> json(%{
      status: "success",
      data: VerificationJSON.index(applications)
    })
  end

  # POST /api/v1/admin/role-verifications/:id/decide
  # body: %{"decision" => "approve" | "reject" | "needs_revision", "notes" => "..."}
  def decide(conn, %{"id" => id} = params) do
    decision = params["decision"] || params["action"]
    notes = params["notes"] || params["admin_notes"]

    case Verification.decide_application(conn.assigns.current_user, id, decision, notes) do
      {:ok, application} ->
        conn
        |> put_status(:ok)
        |> json(%{
          status: "success",
          message: decision_message(application.status),
          data: VerificationJSON.data(application)
        })

      {:error, :not_found} ->
        conn
        |> put_status(:not_found)
        |> json(%{status: "error", message: "Role verification application not found."})

      {:error, :invalid_decision} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{
          status: "error",
          message: "Invalid decision. Use approve, reject, or needs_revision."
        })

      {:error, %Ecto.Changeset{} = changeset} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(ChangesetJSON.error(%{changeset: changeset}))

      {:error, reason} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{status: "error", message: to_string(reason)})
    end
  end

  defp decision_message("approved"), do: "Role verified and badge granted."
  defp decision_message("rejected"), do: "Role application rejected."
  defp decision_message("needs_revision"), do: "Revision requested from applicant."
  defp decision_message(_), do: "Role application updated."
end
