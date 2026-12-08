defmodule Kollective.Repo.Migrations.AddCampaignIdToPosts do
  use Ecto.Migration

  def change do
    alter table(:posts) do
      add :campaign_id, references(:events, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:posts, [:campaign_id])
  end
end
