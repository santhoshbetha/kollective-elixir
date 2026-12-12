# lib/kollective_web/controllers/notifications/notification_controller.ex
defmodule KollectiveWeb.NotificationController do
  use KollectiveWeb, :controller
  alias Kollective.Notifications.Notifications
  alias KollectiveWeb.NotificationJSON

  # Membership/security signals belong to owners and admins. Contributors may
  # still see org social activity (likes, replies, mentions) but not these.
  @org_admin_only_types ~w(
    membership_request
    member_joined
    member_removed
    role_changed
    ownership_transferred
    security_alert
    organization_security
  )

  # ─── ACTION 1: LIST CHRONOLOGICAL ACTIVITY ALERTS ───
  # GET /api/v1/notifications?limit=20&cursor=01J0A...
  def index(conn, params) do
    actor = conn.assigns[:actor] || conn.assigns.current_user
    opts = notification_opts(conn)

    # Fetch alerts with a truthful look-ahead cursor. `next_cursor` stays nil
    # once the active identity's history is exhausted.
    %{notifications: alerts, next_cursor: next_cursor, has_more: has_more} =
      Notifications.list_user_notifications(actor.id, params, opts)

    conn
    |> put_status(:ok)
    |> json(%{
      status: "success",
      data: NotificationJSON.index(%{notifications: alerts}),
      next_cursor: next_cursor && to_string(next_cursor),
      has_more: has_more
    })
  end

  # POST /api/v1/notifications/mark_as_read
  def mark_as_read(conn, _params) do
    actor = conn.assigns[:actor] || conn.assigns.current_user
    opts = notification_opts(conn)
    {count, _} = Notifications.mark_all_as_read(actor.id, opts)

    conn
    |> put_status(:ok)
    |> json(NotificationJSON.marked_as_read(count))
  end

  # POST /api/v1/notifications/:id/mark_as_read
  def mark_as_read_one(conn, %{"id" => id}) do
    actor = conn.assigns[:actor] || conn.assigns.current_user
    opts = notification_opts(conn)
    {count, _} = Notifications.mark_as_read(actor.id, id, opts)

    conn
    |> put_status(:ok)
    |> json(%{status: "success", id: id, marked: count > 0})
  end

  # GET /api/v1/notifications/unread_count
  def unread_count(conn, _params) do
    actor = conn.assigns[:actor] || conn.assigns.current_user
    opts = notification_opts(conn)
    count = Notifications.count_unread_notifications(actor.id, opts)

    conn
    |> put_status(:ok)
    |> json(NotificationJSON.unread_count(count))
  end

  defp notification_opts(conn) do
    org_opts =
      case conn.assigns[:current_organization] do
        %{id: org_id} ->
          [organization_id: org_id]

        _ ->
          case conn.assigns[:current_org_id] do
            org_id when is_binary(org_id) and org_id != "" -> [organization_id: org_id]
            _ -> [organization_id: nil]
          end
      end

    role = to_string(conn.assigns[:org_role] || "")
    org_actor? = is_binary(conn.assigns[:current_org_id]) and conn.assigns[:current_org_id] != ""

    if org_actor? and role not in ["owner", "admin"] do
      Keyword.put(org_opts, :exclude_types, @org_admin_only_types)
    else
      org_opts
    end
  end
end
