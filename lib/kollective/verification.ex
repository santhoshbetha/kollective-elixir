defmodule Kollective.Verification do
  @moduledoc """
  Role verification application workflow.

  Submissions are stored as pending records and the user's active badge/type is
  never changed until an approval decision is recorded. The submission path is
  routed through `Kollective.Verification.Provider`, so automated third-party
  verifiers can be plugged in later without changing controllers or the frontend.
  """
  import Ecto.Query

  alias Kollective.Repo
  alias Kollective.Accounts.User
  alias Kollective.Verification.RoleVerificationApplication

  @roles ~w(scholar journalist organization activist)
  @statuses ~w(pending approved rejected needs_revision)
  @role_atoms %{
    "scholar" => :scholar,
    "journalist" => :journalist,
    "organization" => :organization,
    "activist" => :activist
  }
  @role_badges %{
    "scholar" => "Scholar",
    "journalist" => "ProfessionalTeal",
    "organization" => "PremiumGold",
    "activist" => "SignalRed"
  }

  def roles, do: @roles
  def statuses, do: @statuses

  def provider do
    Application.get_env(
      :kollective,
      :verification_provider,
      Kollective.Verification.AdminReviewProvider
    )
  end

  def create_application(%User{} = user, attrs) do
    attrs = normalize_create_attrs(attrs)
    active_provider = provider()

    changeset =
      %RoleVerificationApplication{
        user_id: user.id,
        provider: active_provider.name()
      }
      |> RoleVerificationApplication.changeset(attrs)

    Repo.transaction(fn ->
      with {:ok, application} <- Repo.insert(changeset),
           {:ok, application} <- active_provider.submit(application, attrs) do
        application
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  def set_citizen_role(%User{} = user) do
    user
    |> Repo.reload!()
    |> Ecto.Changeset.change(type: :citizen, badge_type: "ClassicBlue")
    |> Repo.update()
  end

  def list_for_user(user_id) do
    RoleVerificationApplication
    |> where([a], a.user_id == ^user_id)
    |> order_by([a], desc: a.inserted_at)
    |> preload([:user, :decided_by])
    |> Repo.all()
  end

  def latest_for_user(user_id) do
    RoleVerificationApplication
    |> where([a], a.user_id == ^user_id)
    |> order_by([a], desc: a.inserted_at)
    |> limit(1)
    |> preload([:user, :decided_by])
    |> Repo.one()
  end

  def list_applications(status \\ nil) do
    query =
      RoleVerificationApplication
      |> order_by([a], desc: a.inserted_at)
      |> preload([:user, :decided_by])

    query =
      if status in @statuses do
        where(query, [a], a.status == ^status)
      else
        query
      end

    Repo.all(query)
  end

  def get_application(id) do
    RoleVerificationApplication
    |> preload([:user, :decided_by])
    |> Repo.get(id)
  end

  def decide_application(%User{} = admin, id, decision, notes) do
    Repo.transaction(fn ->
      application =
        Repo.get(RoleVerificationApplication, id) || Repo.rollback(:not_found)

      notes = normalize_text(notes)

      result =
        case normalize_decision(decision) do
          :approve ->
            approve(application, admin, notes)

          :reject ->
            application
            |> Ecto.Changeset.change(
              status: "rejected",
              admin_notes: notes,
              decided_by_id: admin.id,
              decided_at: DateTime.utc_now()
            )
            |> Repo.update!()

          :needs_revision ->
            application
            |> Ecto.Changeset.change(
              status: "needs_revision",
              admin_notes: notes,
              decided_by_id: admin.id,
              decided_at: DateTime.utc_now()
            )
            |> Repo.update!()

          :invalid ->
            Repo.rollback(:invalid_decision)
        end

      Repo.preload(result, [:user, :decided_by])
    end)
  end

  def badge_for_role(role), do: Map.get(@role_badges, to_string(role))

  defp approve(application, admin, notes) do
    role = application.requested_role
    type = Map.fetch!(@role_atoms, role)
    badge = Map.fetch!(@role_badges, role)

    user = Repo.get!(User, application.user_id)

    {:ok, _updated_user} =
      user
      |> Ecto.Changeset.change(type: type, badge_type: badge)
      |> Repo.update()

    application
    |> Ecto.Changeset.change(
      status: "approved",
      admin_notes: notes,
      decided_by_id: admin.id,
      decided_at: DateTime.utc_now()
    )
    |> Repo.update!()
  end

  defp normalize_create_attrs(attrs) do
    credentials =
      attrs["credentials_data"] || attrs[:credentials_data] ||
        attrs["credentials"] || attrs[:credentials] || %{}

    links =
      string_list(
        attrs["reference_links"] || attrs[:reference_links] || attrs["links"] || attrs[:links]
      )

    documents =
      string_list(
        attrs["document_urls"] || attrs[:document_urls] || attrs["documents"] || attrs[:documents]
      )

    %{
      "requested_role" =>
        normalize_text(
          attrs["requested_role"] || attrs[:requested_role] || attrs["role"] || attrs[:role]
        ),
      "credentials_data" => stringify_map_keys(credentials),
      "reference_links" => links,
      "document_urls" => documents,
      "admin_notes" => normalize_text(attrs["notes"] || attrs[:notes])
    }
  end

  defp stringify_map_keys(value) when is_map(value) do
    Map.new(value, fn {key, val} -> {to_string(key), val} end)
  end

  defp stringify_map_keys(_), do: %{}

  defp string_list(value) when is_list(value) do
    value
    |> Enum.map(&normalize_text/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp string_list(value) when is_binary(value) do
    value
    |> String.split(["\n", ","], trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp string_list(_), do: []

  defp normalize_text(nil), do: ""
  defp normalize_text(value) when is_binary(value), do: String.trim(value)
  defp normalize_text(value), do: value |> to_string() |> String.trim()

  defp normalize_decision(decision) do
    case String.downcase(normalize_text(decision)) do
      value when value in ["approve", "approved", "accept", "accepted"] -> :approve
      value when value in ["reject", "rejected", "deny", "denied"] -> :reject
      value when value in ["needs_revision", "revision", "revise"] -> :needs_revision
      _ -> :invalid
    end
  end
end
