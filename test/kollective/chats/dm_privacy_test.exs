defmodule Kollective.Chats.DmPrivacyTest do
  use Kollective.DataCase, async: true

  import Kollective.Factory

  alias Kollective.Chats.Chats

  defp user_with(attrs) do
    user = insert(:user)
    Repo.update!(Ecto.Changeset.change(user, attrs))
  end

  defp follow(recipient, sender) do
    insert(:user_relationship,
      source_id: recipient.id,
      target_id: sender.id,
      type: "follow"
    )
  end

  test "everyone permits any non-blocked sender" do
    sender = user_with(%{})
    recipient = user_with(%{dm_privacy: "everyone"})

    assert Chats.can_message?(sender, recipient)
  end

  test "off blocks everyone, even accounts the recipient follows" do
    sender = user_with(%{})
    recipient = user_with(%{dm_privacy: "off"})
    follow(recipient, sender)

    refute Chats.can_message?(sender, recipient)
  end

  test "following_only permits only accounts the recipient follows" do
    sender = user_with(%{})
    recipient = user_with(%{dm_privacy: "following_only"})

    refute Chats.can_message?(sender, recipient)
    follow(recipient, sender)
    assert Chats.can_message?(sender, recipient)
  end

  test "local_and_state permits same state, city, or local district" do
    district = insert(:political_district, level: 1, state: "TX", country: "US")
    sender = user_with(%{state: "TX", city_name: "Austin", district_l1_id: district.id})
    same_state = user_with(%{dm_privacy: "local_and_state", state: "TX", city_name: "Dallas"})
    same_city = user_with(%{dm_privacy: "local_and_state", state: "CA", city_name: "Austin"})

    same_district =
      user_with(%{
        dm_privacy: "local_and_state",
        state: "CA",
        city_name: "Los Angeles",
        district_l1_id: district.id
      })

    outsider = user_with(%{dm_privacy: "local_and_state", state: "CA", city_name: "San Diego"})

    assert Chats.can_message?(sender, same_state)
    assert Chats.can_message?(sender, same_city)
    assert Chats.can_message?(sender, same_district)
    refute Chats.can_message?(sender, outsider)
  end

  test "blocks override every privacy tier" do
    sender = user_with(%{})
    recipient = user_with(%{dm_privacy: "everyone"})

    insert(:user_relationship,
      source_id: recipient.id,
      target_id: sender.id,
      type: "block"
    )

    refute Chats.can_message?(sender, recipient)
  end

  test "a user cannot message themselves" do
    user = user_with(%{dm_privacy: "everyone"})

    refute Chats.can_message?(user, user)
  end
end
