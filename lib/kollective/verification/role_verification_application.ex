defmodule Kollective.Verification.RoleVerificationApplication do
  @moduledoc """
  A pending request for a verified civic role badge.

  The user's active role/badge is intentionally left unchanged until an admin
  (or a future automated provider) approves the application.
  """
  use Kollective.Schemas.Schema
  import Ecto.Changeset

  @roles ~w(scholar journalist organization activist)
  @statuses ~w(pending approved rejected needs_revision)

  schema "role_verification_applications" do
    field(:requested_role, :string)
    field(:status, :string, default: "pending")
    field(:credentials_data, :map, default: %{})
    field(:reference_links, {:array, :string}, default: [])
    field(:document_urls, {:array, :string}, default: [])
    field(:admin_notes, :string)
    field(:provider, :string, default: "admin_review")
    field(:decided_at, :utc_datetime_usec)

    belongs_to(:user, Kollective.Accounts.User)
    belongs_to(:decided_by, Kollective.Accounts.User)

    timestamps()
  end

  def changeset(application, attrs) do
    application
    |> cast(attrs, [
      :requested_role,
      :status,
      :credentials_data,
      :reference_links,
      :document_urls,
      :admin_notes,
      :provider,
      :decided_at,
      :user_id,
      :decided_by_id
    ])
    |> validate_required([:requested_role, :user_id, :credentials_data])
    |> validate_inclusion(:requested_role, @roles)
    |> validate_inclusion(:status, @statuses)
    |> validate_list_presence(:reference_links)
    |> validate_list_presence(:document_urls)
    |> validate_credentials_present()
    |> foreign_key_constraint(:user_id)
    |> foreign_key_constraint(:decided_by_id)
  end

  defp validate_list_presence(changeset, field) do
    case get_field(changeset, field) do
      list when is_list(list) and length(list) > 0 ->
        changeset

      _ ->
        add_error(changeset, field, "must include at least one entry")
    end
  end

  defp validate_credentials_present(changeset) do
    case get_field(changeset, :credentials_data) do
      value when is_map(value) and map_size(value) > 0 ->
        changeset

      _ ->
        add_error(changeset, :credentials_data, "add credential or affiliation details")
    end
  end
end
