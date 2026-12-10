defmodule Kollective.Repo.Migrations.CreateUserLocationHistories do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add_if_not_exists :state_updated_at, :utc_datetime
    end

    create_if_not_exists table(:user_location_histories, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :previous_state, :string
      add :new_state, :string
      add :previous_street_address, :string
      add :previous_city, :string
      add :previous_districts, :map, default: %{}
      add :change_reason, :string
      add :inserted_at, :utc_datetime, null: false
    end

    create_if_not_exists index(:user_location_histories, [:user_id])
    create_if_not_exists index(:user_location_histories, [:inserted_at])
  end
end
