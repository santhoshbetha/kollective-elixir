defmodule Kollective.Repo.Migrations.AddDmPrivacyToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :dm_privacy, :string, default: "everyone", null: false
    end

    create constraint(
             :users,
             :dm_privacy_valid,
             check: "dm_privacy IN ('everyone', 'local_and_state', 'following_only', 'off')"
           )
  end
end
