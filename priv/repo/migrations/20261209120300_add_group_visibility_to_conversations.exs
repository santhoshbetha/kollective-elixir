defmodule Kollective.Repo.Migrations.AddGroupVisibilityToConversations do
  use Ecto.Migration

  def change do
    alter table(:conversations) do
      add :visibility, :string, default: "private", null: false
      add :description, :text
      add :topic, :string
      add :city, :string
      add :state, :string
      add :district_codes, {:array, :string}, default: []
      add :creator_id, references(:users, type: :binary_id, on_delete: :nilify_all)
    end

    create constraint(
             :conversations,
             :conversation_visibility_valid,
             check: "visibility IN ('local_room', 'public', 'private')"
           )

    create index(:conversations, [:visibility])
    create index(:conversations, [:creator_id])
    create index(:conversations, [:topic])
  end
end
