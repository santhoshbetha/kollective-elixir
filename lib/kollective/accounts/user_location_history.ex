defmodule Kollective.Accounts.UserLocationHistory do
  @moduledoc """
  Immutable audit trail for state/province and street-address lifecycle changes.
  """
  use Kollective.Schemas.Schema

  schema "user_location_histories" do
    belongs_to(:user, Kollective.Accounts.User)

    field(:previous_state, :string)
    field(:new_state, :string)
    field(:previous_street_address, :string)
    field(:previous_city, :string)
    field(:previous_districts, :map, default: %{})
    field(:change_reason, :string)

    timestamps(updated_at: false)
  end

  @doc false
  def changeset(history, attrs) do
    history
    |> cast(attrs, [
      :user_id,
      :previous_state,
      :new_state,
      :previous_street_address,
      :previous_city,
      :previous_districts,
      :change_reason
    ])
    |> validate_required([:user_id, :change_reason])
    |> foreign_key_constraint(:user_id)
  end
end
