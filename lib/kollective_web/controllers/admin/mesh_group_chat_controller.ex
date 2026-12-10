defmodule KollectiveWeb.Admin.MeshGroupChatController do
  use KollectiveWeb, :controller
  require Logger

  alias Kollective.Repo
  alias Kollective.Chats.Conversation

  @visibilities ["local_room", "public", "private"]

  @doc """
  POST /api/v1/admin/chat_groups
  Creates a relational group thread entry inside PostgreSQL via Ecto,
  while propagating the live room metadata into the distributed Mnesia cluster layout.
  """
  def create(conn, params) do
    current_user = conn.assigns[:current_user] || conn.assigns[:user]
    group_params = Map.get(params, "group", params)
    title = group_params |> Map.get("title") |> to_string_or_nil()
    description = Map.get(group_params, "description", "")
    topic = group_params |> Map.get("topic") |> to_string_or_nil()
    visibility = normalize_visibility(Map.get(group_params, "visibility"))

    {city, state, district_codes} =
      jurisdiction_attrs(group_params, current_user, visibility)

    # 1️⃣ ARRANGE THE RELATIONAL ECOSYSTEM CONTRACT:
    # We build a list of participants map blocks. Ecto's cast_assoc/3 will process
    # these entries to create row mappings inside your "participants" table automatically.
    # We seed the room with the creator user's account ID right away.
    creator_participant = %{"user_id" => current_user.id}

    # Process optional initial group invitees list if passed by our React configuration modal
    invited_participants =
      case Map.get(group_params, "invitee_ids", []) do
        list when is_list(list) -> Enum.map(list, fn uid -> %{"user_id" => uid} end)
        _ -> []
      end

    sql_attrs = %{
      "title" => title,
      "is_group" => true,
      "visibility" => visibility,
      "description" => description,
      "topic" => topic,
      "city" => city,
      "state" => state,
      "district_codes" => district_codes,
      "participants" => [creator_participant | invited_participants]
    }

    # 2️⃣ COMMIT TO LOCAL POSTGRES DISK PERSISTENCE STORAGE
    changeset = Conversation.changeset(%Conversation{creator_id: current_user.id}, sql_attrs)

    case Repo.insert(changeset) do
      {:ok, conversation} ->
        # 3️⃣ 🚀 INJECT IN-MEMORY CLUSTER-WIDE REPLICATION LAYER (MNESIA)
        # Mirrors the group room instance down to every node on the libcluster mesh instantly
        now_iso = DateTime.utc_now() |> DateTime.to_iso8601()

        mnesia_record = {
          :distributed_chat_groups,
          to_string(conversation.id),
          conversation.title,
          description,
          # Fits your application's tab categorization keys
          "cause",
          now_iso
        }

        case :mnesia.transaction(fn -> :mnesia.write(mnesia_record) end) do
          {:atomic, :ok} ->
            conn
            |> put_status(:created)
            |> json(%{
              status: "success",
              data: %{
                id: to_string(conversation.id),
                title: conversation.title,
                visibility: conversation.visibility,
                topic: conversation.topic,
                description: conversation.description
              }
            })

          {:aborted, reason} ->
            Logger.warning(
              "⚠️ [GROUP MESH EXCEPTION]: Mnesia write skipped, but SQL committed: #{inspect(reason)}"
            )

            conn
            |> put_status(:created)
            |> json(%{
              status: "success",
              data: %{
                id: to_string(conversation.id),
                title: conversation.title,
                visibility: conversation.visibility,
                topic: conversation.topic,
                description: conversation.description
              },
              warning:
                "Mesh memory propagation delayed. Room running over SQL persistence fallback mode."
            })
        end

      {:error, %Ecto.Changeset{} = changeset} ->
        # Parse and output changeset verification parameters cleanly
        errors =
          Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
            Enum.reduce(opts, msg, fn {k, v}, acc ->
              String.replace(acc, "%{#{k}}", to_string(v))
            end)
          end)

        conn
        |> put_status(:unprocessable_entity)
        |> json(%{error: "Failed to allocate relational group boundaries.", details: errors})
    end
  end

  defp normalize_visibility(value) do
    case value |> to_string_or_nil() |> then(&(&1 && String.downcase(&1))) do
      v when v in @visibilities -> v
      _ -> "private"
    end
  end

  defp jurisdiction_attrs(_params, _user, "public"), do: {nil, nil, []}

  defp jurisdiction_attrs(_params, _user, "private"), do: {nil, nil, []}

  defp jurisdiction_attrs(params, user, "local_room") do
    city =
      params |> Map.get("city") |> to_string_or_nil() ||
        user.city_name

    state =
      params |> Map.get("state") |> to_string_or_nil() ||
        user.state

    district_codes =
      case Map.get(params, "district_codes") do
        list when is_list(list) ->
          list |> Enum.reject(&is_nil/1) |> Enum.map(&to_string/1)

        _ ->
          [user.district_l1_id, user.district_l2_id, user.district_l3_id]
          |> Enum.reject(&is_nil/1)
          |> Enum.map(&to_string/1)
      end

    {city, state, district_codes}
  end

  defp jurisdiction_attrs(_params, _user, _visibility), do: {nil, nil, []}

  defp to_string_or_nil(nil), do: nil

  defp to_string_or_nil(value) do
    case String.trim(to_string(value)) do
      "" -> nil
      trimmed -> trimmed
    end
  end
end
