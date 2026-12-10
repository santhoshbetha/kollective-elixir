defmodule Kollective.Chats.Conversation do
  use Kollective.Schemas.Schema

  schema "conversations" do
    # Optional for group DMs
    field(:title, :string)
    field(:is_group, :boolean, default: false)
    field(:status, :string, default: "active")
    field(:is_request, :boolean, default: false)
    belongs_to(:requested_by, Kollective.Accounts.User, foreign_key: :requested_by_id)

    # --- 3-tier group visibility & discovery metadata ---
    # "local_room" | "public" | "private"
    field(:visibility, :string, default: "private")
    field(:description, :string)
    field(:topic, :string)
    field(:city, :string)
    field(:state, :string)
    field(:district_codes, {:array, :string}, default: [])
    belongs_to(:creator, Kollective.Accounts.User, foreign_key: :creator_id)

    has_many(:participants, Kollective.Chats.Participant)
    has_many(:messages, Kollective.Chats.Message)
    timestamps()
  end

  @doc """
  Unified relational changeset.
  Casts the base attributes and structurally maps nested participants collection pools.
  """
  def changeset(conversation, attrs) do
    conversation
    |> cast(attrs, [
      :title,
      :is_group,
      :status,
      :is_request,
      :requested_by_id,
      :visibility,
      :description,
      :topic,
      :city,
      :state,
      :district_codes
    ])
    |> validate_required([:title])
    |> validate_inclusion(:status, ["active", "pending"])
    |> validate_inclusion(:visibility, ["local_room", "public", "private"])
    # 🚀 CAST NESTED RELATIONSHIPS:
    # This instructs Ecto to look for a "participants" list inside your parameters map
    # and safely pass each item into your Participant.changeset/2 module.
    |> cast_assoc(:participants, required: true)
  end
end
