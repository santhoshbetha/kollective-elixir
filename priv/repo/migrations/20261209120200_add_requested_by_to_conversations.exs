defmodule Kollective.Repo.Migrations.AddRequestedByToConversations do
  use Ecto.Migration

  def change do
    alter table(:conversations) do
      add :requested_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
    end

    create index(:conversations, [:requested_by_id])
  end
end
