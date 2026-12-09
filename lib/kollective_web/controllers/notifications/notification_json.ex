# lib/kollective_web/controllers/notifications/notification_json.ex
defmodule KollectiveWeb.NotificationJSON do
  @moduledoc """
  Unified Standalone Notification Serializer.
  Outputs clean timeline activity shapes safely for the React frontend.
  """

  alias Kollective.Accounts.User

  @doc """
  Serializes a list of notification records.
  """
  def index(%{notifications: notifications}) do
    Enum.map(notifications, &data/1)
  end

  def index(notifications) when is_list(notifications) do
    Enum.map(notifications, &data/1)
  end

  @doc """
  Serializes a single notification record.
  """
  def show(%{notification: notification}) do
    %{data: data(notification)}
  end

  def show(notification) do
    %{data: data(notification)}
  end

  @doc """
  Formats unread notification count response.
  """
  def unread_count(count) do
    %{status: "success", count: count, unread_count: count}
  end

  @doc """
  Formats marked as read response.
  """
  def marked_as_read(count) do
    %{
      status: "success",
      message: "#{count} notifications marked as read"
    }
  end

  @doc """
  Serializes a single notification entity.
  """
  def data(notification) do
    target_url = target_url(notification)
    metadata = notification.metadata || %{}

    %{
      id: to_string(notification.id),
      # "mention", "reply", "follow", "upvote"
      type: notification.type,
      is_read: notification.read || false,
      preview_text: preview_text(notification),
      inserted_at: format_timestamp(notification.inserted_at),

      # Strategic / routing metadata keeps deep-links stable across clients
      metadata: metadata,
      title: Map.get(metadata, "title") || Map.get(metadata, "event_title"),
      body: Map.get(metadata, "body") || Map.get(metadata, "message"),

      # Actor Metadata profile footprint
      actor: serialize_actor(notification.actor),
      user: serialize_actor(notification.actor),

      # Target metadata maps allow React to route clicks dynamically
      target: %{
        id: to_string(notification.target_id),
        # "Post", "Event", "User", "Organization", "BusinessProposal"
        type: notification.target_type,
        url: target_url
      },
      target_url: target_url
    }
  end

  # ─── DEEP-LINK RESOLUTION ────────────────────────────────────────────────
  # Notifications carry polymorphic target ids. Resolve them into stable SPA
  # routes so every row in the React feed is one-click actionable.
  defp target_url(notification) do
    meta = notification.metadata || %{}
    target_id = notification.target_id && to_string(notification.target_id)
    type = notification.type
    target_type = notification.target_type

    cond do
      type == "follow" ->
        actor = notification.actor
        handle = actor && (Map.get(actor, :username) || Map.get(actor, :handle))

        if handle do
          "/@#{handle}"
        else
          "/notifications"
        end

      type in ["like", "favourite", "reply", "mention", "reblog"] ->
        post_id = meta["post_id"] || notification.post_id || target_id
        if post_id, do: "/post/#{post_id}", else: "/notifications"

      type in [
        "event",
        "event_reminder",
        "event_update",
        "participation_accepted",
        "participation_request"
      ] ->
        event_id = meta["event_id"] || notification.event_id || target_id
        if event_id, do: "/events/#{event_id}", else: "/events"

      type in ["business_endorsement", "business_proposal", "coop_invite"] ->
        case meta["business_type"] || meta["target_kind"] do
          kind when kind in ["proposal", "business_proposal"] ->
            proposal_id = meta["proposal_id"] || target_id
            if proposal_id, do: "/proposals/#{proposal_id}", else: "/businesses"

          _ ->
            business_id = meta["business_id"] || target_id
            if business_id, do: "/businesses/#{business_id}", else: "/businesses"
        end

      target_type in ["Organization", "organization", "Invitation"] ->
        "/settings?tab=invitations"

      target_type in ["BusinessProposal", "proposal"] ->
        if target_id, do: "/proposals/#{target_id}", else: "/businesses"

      target_type in ["Business", "business"] ->
        if target_id, do: "/businesses/#{target_id}", else: "/businesses"

      target_type in ["Event", "event"] ->
        if target_id, do: "/events/#{target_id}", else: "/events"

      target_type in ["Post", "post", "Comment", "comment"] ->
        if target_id, do: "/post/#{target_id}", else: "/notifications"

      is_binary(target_id) and target_id != "" ->
        "/notifications"

      true ->
        "/notifications"
    end
  end

  defp preview_text(notification) do
    metadata = notification.metadata || %{}

    Map.get(metadata, "preview") ||
      Map.get(metadata, "message") ||
      Map.get(metadata, :preview) ||
      Map.get(metadata, :message) ||
      "interacted with your profile."
  end

  defp format_timestamp(%DateTime{} = dt) do
    Calendar.strftime(dt, "%Y-%m-%dT%H:%M:%SZ")
  end

  defp format_timestamp(%NaiveDateTime{} = dt) do
    Calendar.strftime(dt, "%Y-%m-%dT%H:%M:%SZ")
  end

  defp format_timestamp(_), do: nil

  defp serialize_actor(%User{} = actor) do
    avatar = KollectiveWeb.AccountJSON.resolve_avatar(actor) || "/default-avatar.jpg"

    %{
      id: to_string(actor.id),
      username: actor.username,
      name: actor.display_name || actor.username,
      avatar: avatar,
      avatar_url: avatar,
      type: role_for(actor),
      badge_type: actor.badge_type,
      is_verified: actor.is_verified || false,
      city_name: actor.city_name,
      state: actor.state
    }
  end

  defp serialize_actor(%{id: id, username: username} = actor) do
    avatar =
      Kollective.Storage.permanent_media_url(Map.get(actor, :avatar_url)) ||
        "/default-avatar.jpg"

    %{
      id: to_string(id),
      username: username,
      name: Map.get(actor, :name) || Map.get(actor, :display_name) || username,
      avatar: avatar,
      avatar_url: avatar,
      type: Map.get(actor, :type) || Map.get(actor, :role) || "citizen",
      badge_type: Map.get(actor, :badge_type),
      is_verified: Map.get(actor, :is_verified, false)
    }
  end

  defp serialize_actor(_), do: nil

  # Civic role badge used by the React notification avatars.
  defp role_for(%User{} = actor) do
    cond do
      actor.type == :organization -> "organization"
      actor.type in [:scholar, :journalist, :activist] -> Atom.to_string(actor.type)
      actor.is_verified_candidate -> "candidate"
      actor.is_verified -> "verified"
      true -> "citizen"
    end
  end

  defp role_for(_), do: "citizen"
end
