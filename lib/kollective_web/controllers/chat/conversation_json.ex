defmodule KollectiveWeb.ConversationJSON do
  @moduledoc """
  🔒 CRYPTOGRAPHIC INBOX FEED JSON VIEW LAYER
  Serializes E2EE conversation metadata containers, maps dynamic unread indicators,
  and structures partner profile cards to protect user interface legibility.
  """
  alias Kollective.Chats.Chats

  @doc """
  Renders a single conversation wrapper.
  """
  def show(%{conversation: conversation, current_user_id: current_user_id}) do
    %{data: data(conversation, current_user_id)}
  end

  @doc """
  Renders a list of conversations for index actions.
  """
  def index(%{conversations: conversations, current_user_id: current_user_id}) do
    %{data: index(conversations, current_user_id)}
  end

  def index(conversations, current_user_id) when is_list(conversations) do
    Enum.map(conversations, &data(&1, current_user_id))
  end

  @doc """
  Renders the discoverable group directory cards.
  """
  def group_index(conversations, %Kollective.Accounts.User{} = current_user)
      when is_list(conversations) do
    Enum.map(conversations, &group_card(&1, current_user))
  end

  @doc """
  Serializes a single conversation entity map.
  """
  def data(conversation, current_user_id) do
    last_msg =
      case Map.get(conversation, :messages) do
        messages when is_list(messages) -> List.first(messages)
        _ -> nil
      end

    other_party = other_user(conversation.participants, current_user_id)

    # 🚀 ACCELERATION NOTE:
    # If your Chats context precalculates unread counts via a join statement,
    # read directly from a virtual field mapping like `conversation.unread_count`.
    unread_count =
      case Map.get(conversation, :unread_count) do
        nil ->
          if Chats.is_participant?(conversation.id, current_user_id) do
            Chats.get_unread_count(conversation.id, current_user_id)
          else
            0
          end

        count ->
          count
      end

    is_group = Map.get(conversation, :is_group, false)
    status = Map.get(conversation, :status) || "active"
    is_request = Map.get(conversation, :is_request) || false
    visibility = Map.get(conversation, :visibility) || if(is_group, do: "private", else: nil)

    %{
      id: to_string(conversation.id),
      title: Map.get(conversation, :title),
      name: Map.get(conversation, :title),
      is_group: is_group,
      type: if(is_group, do: "group", else: "direct"),
      status: status,
      is_request: is_request,
      requested_by_id:
        if(conversation.requested_by_id, do: to_string(conversation.requested_by_id), else: nil),
      visibility: visibility,
      visibility_label: visibility_label(visibility),
      description: Map.get(conversation, :description),
      topic: Map.get(conversation, :topic),
      city: Map.get(conversation, :city),
      state: Map.get(conversation, :state),
      district_codes: Map.get(conversation, :district_codes) || [],
      jurisdiction_label: jurisdiction_label(conversation),
      member_count: member_count(conversation),
      is_member: is_member?(conversation, current_user_id),
      e2ee: visibility in ["private", nil],
      creator: creator_meta(Map.get(conversation, :creator)),
      updated_at: conversation.updated_at,
      unread_count: unread_count,
      other_user: other_party,
      last_message: serialize_last_message(last_msg)
    }
  end

  @doc """
  Serializes a directory card, extending the base conversation payload with
  discovery metadata used by `/chats/groups`.
  """
  def group_card(conversation, %Kollective.Accounts.User{} = current_user) do
    conversation
    |> data(current_user.id)
    |> Map.merge(%{
      member_count: member_count(conversation),
      is_member: is_member?(conversation, current_user.id),
      creator: creator_meta(Map.get(conversation, :creator))
    })
  end

  # --- Private Structural Extraction Helpers ---

  defp visibility_label("local_room"), do: "Local Civic Room"
  defp visibility_label("public"), do: "Public Civic Room"
  defp visibility_label("private"), do: "E2EE Verified"
  defp visibility_label(_), do: nil

  defp jurisdiction_label(%{is_group: true} = conversation) do
    city = presence(Map.get(conversation, :city))
    state = presence(Map.get(conversation, :state))

    district =
      conversation
      |> Map.get(:district_codes, [])
      |> List.wrap()
      |> List.first()
      |> districtsplay_code()

    cond do
      city && district -> "#{city} / #{district}"
      city && state -> "#{city}, #{state}"
      state && district -> "#{state} / #{district}"
      city -> city
      state -> state
      true -> nil
    end
  end

  defp jurisdiction_label(_), do: nil

  # ULIDs are too long to be a readable jurisdiction label, so only surface
  # short human district codes such as "TX-10".
  defp districtsplay_code(code) when is_binary(code) do
    trimmed = String.trim(code)
    if trimmed != "" and String.length(trimmed) <= 12, do: trimmed, else: nil
  end

  defp districtsplay_code(_), do: nil

  defp presence(value) when is_binary(value) do
    trimmed = String.trim(value)
    if trimmed == "", do: nil, else: trimmed
  end

  defp presence(_), do: nil

  defp member_count(%{participants: participants}) when is_list(participants),
    do: length(participants)

  defp member_count(_), do: 0

  defp is_member?(%{participants: participants}, user_id) when is_list(participants) do
    Enum.any?(participants, fn p -> to_string(p.user_id) == to_string(user_id) end)
  end

  defp is_member?(_, _), do: false

  defp creator_meta(%Kollective.Accounts.User{} = user) do
    avatar = KollectiveWeb.AccountJSON.resolve_avatar(user) || "/default-avatar.jpg"

    %{
      id: to_string(user.id),
      username: user.username,
      name: user.display_name || user.username,
      display_name: user.display_name || user.username,
      handle: "@#{user.username}",
      avatar: avatar,
      avatar_url: avatar,
      type: to_string(user.type || :citizen),
      badge_type: user.badge_type,
      role: to_string(user.role || :user),
      is_verified: user.is_verified || false
    }
  end

  defp creator_meta(_), do: nil

  defp other_user(participants, current_user_id) when is_list(participants) do
    participants
    |> Enum.find(fn p -> to_string(p.user_id) != to_string(current_user_id) end)
    |> case do
      nil ->
        %{username: "Deleted User", avatar: nil, user_id: nil}

      participant ->
        user = Map.get(participant, :user)

        case user do
          %Kollective.Accounts.User{} ->
            avatar =
              KollectiveWeb.AccountJSON.resolve_avatar(user) || "/default-avatar.jpg"

            %{
              id: to_string(user.id),
              username: user.username,
              name: user.display_name || user.username,
              display_name: user.display_name || user.username,
              handle: "@#{user.username}",
              avatar: avatar,
              avatar_url: avatar,
              type: to_string(user.type || :citizen),
              badge_type: user.badge_type,
              is_verified: user.is_verified || false,
              public_key: Map.get(participant, :public_key)
            }

          _ ->
            %{username: "Deleted User", avatar: nil, user_id: nil}
        end
    end
  end

  defp other_user(_, _),
    do: %{username: "Deleted User", avatar: nil, user_id: nil}

  defp serialize_last_message(nil), do: nil

  defp serialize_last_message(last_msg) do
    %{
      id: to_string(last_msg.id),
      sender_id: to_string(last_msg.sender_id),

      # 🚀 EXTENSION COMPATIBILITY MATRICES:
      # Feeds text parameters to help preview chat strings inside sidebars
      text: last_msg.encrypted_content,
      content: last_msg.encrypted_content,
      encrypted_content: last_msg.encrypted_content,
      inserted_at: last_msg.inserted_at
    }
  end
end
