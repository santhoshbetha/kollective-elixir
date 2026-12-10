defmodule KollectiveWeb.ConversationController do
  use KollectiveWeb, :controller

  alias Kollective.Repo
  alias Kollective.Accounts.Accounts
  alias Kollective.Accounts.User
  alias Kollective.Chats.Chats
  alias KollectiveWeb.ConversationJSON

  @doc """
  GET /api/v1/conversations
  Fetches the active user's inbox list, including preloaded last messages and partner public keys [1.4].
  """
  def index(conn, _params) do
    current_user = conn.assigns[:current_user] || conn.assigns[:user]

    # Fetch recent conversations from your Chats context
    query = Chats.list_my_conversations(current_user.id)
    conversations = Repo.all(query)

    conn
    |> put_status(:ok)
    |> json(%{data: ConversationJSON.index(conversations, current_user.id)})
  end

  @doc """
  POST /api/v1/conversations
  Finds or creates a 1-on-1 direct message conversation between current_user and target user.
  """
  def create(conn, params) do
    current_user = conn.assigns[:current_user] || conn.assigns[:user]

    target_user_id = Map.get(params, "user_id") || Map.get(params, "recipient_id")

    target_user =
      cond do
        target_user_id != nil ->
          Repo.get(User, target_user_id)

        username = Map.get(params, "username") || Map.get(params, "handle") ->
          clean_name = String.replace(to_string(username), ~r/^@/, "")

          Repo.get_by(User, username: clean_name) || Repo.get_by(User, handle: "@" <> clean_name) ||
            Repo.get_by(User, handle: clean_name)

        true ->
          nil
      end

    case target_user do
      nil ->
        conn
        |> put_status(:not_found)
        |> json(%{error: "Target user profile not found."})

      %User{id: target_id} = target_user ->
        if Chats.can_message?(current_user, target_user) do
          status =
            if Accounts.following?(target_user.id, current_user.id), do: "active", else: "pending"

          case Chats.get_or_create_1on1(current_user.id, target_id, status: status) do
            {:ok, conversation} ->
              conv_id = to_string(conversation.id)

              conn
              |> put_status(:ok)
              |> json(%{
                id: conv_id,
                conversation_id: conv_id,
                status: conversation.status,
                is_request: conversation.is_request,
                data: %{
                  id: conv_id,
                  status: conversation.status,
                  is_request: conversation.is_request
                }
              })

            {:error, _reason} ->
              conn
              |> put_status(:unprocessable_entity)
              |> json(%{error: "Unable to create conversation thread."})
          end
        else
          conn
          |> put_status(:forbidden)
          |> json(%{
            code: "DM_RESTRICTED",
            message: "This member is not accepting direct messages."
          })
        end
    end
  end

  @doc """
  GET /api/v1/conversations/groups/discover
  Lists discoverable group rooms. Private rooms are never returned.
  Supports ?tab=all|local|public, ?topic=, ?q= and pagination.
  """
  def discover(conn, params) do
    current_user = conn.assigns[:current_user] || conn.assigns[:user]

    limit = params |> Map.get("limit") |> parse_positive_int(24) |> min(60) |> max(1)
    offset = params |> Map.get("offset") |> parse_positive_int(0) |> max(0)

    {groups, total} =
      Chats.discover_groups(current_user,
        tab: Map.get(params, "tab", "all"),
        topic: Map.get(params, "topic"),
        q: Map.get(params, "q"),
        limit: limit,
        offset: offset
      )

    conn
    |> put_status(:ok)
    |> json(%{
      data: ConversationJSON.group_index(groups, current_user),
      meta: %{total: total, limit: limit, offset: offset}
    })
  end

  @doc """
  POST /api/v1/conversations/:conversation_id/join
  Idempotently joins a public or eligible local room. Private rooms are invite-only.
  """
  def join(conn, %{"conversation_id" => conversation_id}) do
    current_user = conn.assigns[:current_user] || conn.assigns[:user]

    case Chats.join_group(conversation_id, current_user) do
      {:ok, conversation} ->
        conn
        |> put_status(:ok)
        |> json(%{
          status: "success",
          data: ConversationJSON.data(conversation, current_user.id)
        })

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "Conversation not found."})

      {:error, :not_group} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "This conversation is not a group room."})

      {:error, :invite_only} ->
        conn
        |> put_status(:forbidden)
        |> json(%{code: "GROUP_INVITE_ONLY", message: "This group is invite-only"})

      {:error, :restricted} ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          code: "GROUP_LOCAL_ONLY",
          message: "This room is restricted to local residents"
        })
    end
  end

  @doc """
  PATCH /api/v1/conversations/:conversation_id/accept
  Accepts a pending direct message request.
  """
  def accept(conn, %{"conversation_id" => conversation_id}) do
    current_user = conn.assigns[:current_user] || conn.assigns[:user]

    case Chats.accept_request(conversation_id, current_user.id) do
      {:ok, conversation} ->
        conn
        |> put_status(:ok)
        |> json(%{
          status: "success",
          data: ConversationJSON.data(conversation, current_user.id)
        })

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "Conversation not found."})

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "You are not a participant."})

      {:error, :requester} ->
        conn
        |> put_status(:forbidden)
        |> json(%{
          code: "DM_REQUEST_OWNER",
          message: "Only the recipient can accept this request."
        })

      {:error, :not_a_request} ->
        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "Conversation is not a request."})
    end
  end

  @doc """
  DELETE /api/v1/conversations/:conversation_id
  Declines/deletes a pending direct message request.
  """
  def delete(conn, %{"conversation_id" => conversation_id}) do
    current_user = conn.assigns[:current_user] || conn.assigns[:user]

    case Chats.decline_request(conversation_id, current_user.id) do
      {:ok, _conversation} ->
        conn |> put_status(:ok) |> json(%{status: "success"})

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "Conversation not found."})

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> json(%{error: "You are not a participant."})
    end
  end

  defp parse_positive_int(nil, default), do: default

  defp parse_positive_int(value, _default) when is_integer(value) and value >= 0, do: value

  defp parse_positive_int(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {int, _} when int >= 0 -> int
      _ -> default
    end
  end

  defp parse_positive_int(_, default), do: default
end
