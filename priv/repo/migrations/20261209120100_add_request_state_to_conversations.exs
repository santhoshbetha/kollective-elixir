defmodule Kollective.Repo.Migrations.AddRequestStateToConversations do
  use Ecto.Migration

  def change do
    alter table(:conversations) do
      add :status, :string, default: "active", null: false
      add :is_request, :boolean, default: false, null: false
    end

    create constraint(
             :conversations,
             :conversation_status_valid,
             check: "status IN ('active', 'pending')"
           )
  end
end
