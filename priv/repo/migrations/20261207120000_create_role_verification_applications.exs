defmodule Kollective.Repo.Migrations.CreateRoleVerificationApplications do
  use Ecto.Migration

  def change do
    create table(:role_verification_applications, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :requested_role, :string, null: false
      add :status, :string, null: false, default: "pending"
      add :credentials_data, :map, null: false, default: %{}
      add :reference_links, {:array, :string}, null: false, default: []
      add :document_urls, {:array, :string}, null: false, default: []
      add :admin_notes, :text
      add :provider, :string, null: false, default: "admin_review"
      add :decided_at, :utc_datetime_usec

      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false

      add :decided_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)

      timestamps()
    end

    create index(:role_verification_applications, [:user_id])
    create index(:role_verification_applications, [:status, :inserted_at])
    create index(:role_verification_applications, [:requested_role])
    create index(:role_verification_applications, [:decided_by_id])
  end
end
