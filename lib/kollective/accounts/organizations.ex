defmodule Kollective.Accounts.Organizations do
  @moduledoc """
  The Organizations context.
  Handles organization membership, invitations, role modifications, and ownership transfers.
  """
  import Ecto.Query, warn: false
  alias Kollective.Repo
  alias Ecto.Multi
  alias Kollective.Accounts.{User, OrganizationMembership}
  alias Kollective.Workers.OrgNotificationWorker
  alias Kollective.Accounts.AuditLog
  alias Kollective.OrganizationMailer

  # Define expiration constant
  @invite_expiry_days 7
  @max_owned_organizations 3
  @reserved_handles ~w(admin support kollective staff official news help security)
  @reserved_prefixes ~w(kollective_ admin_ support_ official_ security_ staff_ help_)

  @doc """
  Allows a real-world user to request access to an organization actor profile.
  """
  def request_organization_join(user_id, organization_id) do
    # Verify the target is actually an organization account type
    case Repo.get(User, organization_id) do
      %User{type: :organization} ->
        %OrganizationMembership{}
        |> OrganizationMembership.changeset(%{
          user_id: user_id,
          organization_id: organization_id,
          status: :pending,
          role: :contributor
        })
        |> Repo.insert()

      _ ->
        {:error, :invalid_target_account}
    end
  end

  @doc """
  Allows an organization administrator to approve or reject a pending request.
  """
  def process_join_request(%User{} = manager, membership_id, action)
      when action in [:approved, :rejected] do
    membership = Repo.get!(OrganizationMembership, membership_id)

    # 1. ENFORCE OWNERSHIP SECURITY: Verify the manager is an approved ADMIN or OWNER
    is_admin? =
      Repo.exists?(
        from(m in OrganizationMembership,
          where:
            m.organization_id == ^membership.organization_id and m.user_id == ^manager.id and
              m.role in [:admin, :owner] and m.status in [:approved, :active]
        )
      )

    if not is_admin? do
      {:error, :unauthorized}
    else
      Multi.new()
      # Step A: Atomic status update switch
      |> Multi.update(
        :membership,
        OrganizationMembership.changeset(membership, %{status: action})
      )
      # Step B: ASYNC LIFE-CYCLE SCHEDULING (Offload heavy Swoosh emails entirely to an Oban queue)
      |> Multi.run(:enqueue_email, fn _repo, _changes ->
        %{
          "user_id" => membership.user_id,
          "organization_id" => membership.organization_id,
          "action" => Atom.to_string(action)
        }
        |> OrgNotificationWorker.new()
        |> Oban.insert!()

        {:ok, :notified}
      end)
      |> Repo.transaction()
    end
  end

  @doc """
  Fetches all organization accounts a specific user is authorized to post under.
  """
  def list_authorized_organizations(user_id) do
    from(u in User,
      join: m in OrganizationMembership,
      on: m.organization_id == u.id,
      where: m.user_id == ^user_id and m.status == :approved,
      select: %{id: u.id, username: u.username, badge_type: u.badge_type}
    )
    |> Repo.all()
  end

  @doc """
  Fetches all approved or active organization memberships for a user, with preloaded organizations.
  """
  def list_user_memberships(user_id) do
    from(m in OrganizationMembership,
      where: m.user_id == ^user_id and m.status in [:approved, :active],
      preload: [:organization]
    )
    |> Repo.all()
  end

  @doc """
  Searches for organization accounts matching a query string.
  """
  def search_organizations_by_type(query_str) when is_binary(query_str) do
    if String.trim(query_str) == "" do
      []
    else
      search_term = "%#{String.downcase(query_str)}%"

      from(u in User,
        where: u.type == :organization,
        where: u.is_active == true,
        where:
          fragment(
            "LOWER(?) LIKE ? or LOWER(?) LIKE ?",
            u.username,
            ^search_term,
            u.display_name,
            ^search_term
          ),
        order_by: [asc: u.username],
        limit: 20
      )
      |> Repo.all()
    end
  end

  @doc """
  Creates a new organization account plus an active owner membership for the
  initiating personal user. Organization accounts cannot sign in directly; the
  owner's personal session is used to publish under the organization identity.
  """
  def create_organization(%User{} = owner, attrs \\ %{}) do
    display_name =
      attrs["display_name"] || attrs["name"] || attrs["organization_name"] ||
        ""
        |> to_string()
        |> String.trim()

    username =
      attrs["username"] || attrs["handle"] ||
        display_name
        |> to_string()
        |> String.trim()
        |> String.trim_leading("@")
        |> String.downcase()
        |> String.replace(~r/[^a-z0-9_]+/u, "_")
        |> String.trim("_")
        |> String.slice(0, 20)

    org_type =
      (attrs["org_type"] || attrs["organization_type"] || "civic_activist_group")
      |> to_string()
      |> String.downcase()

    mission = attrs["mission"] || attrs["bio"] || ""
    city_name = attrs["city_name"] || attrs["city"] || owner.city_name
    state = attrs["state"] || owner.state
    country = attrs["country"] || owner.country || "US"
    website = attrs["website"] || attrs["official_website"]

    email =
      attrs["email"] ||
        "org-#{username}-#{System.unique_integer([:positive])}@organizations.kollective.local"

    password = :crypto.strong_rand_bytes(24) |> Base.url_encode64(padding: false)

    cond do
      display_name == "" or username == "" ->
        {:error, :invalid_organization_name}

      owned_active_organizations_count(owner.id) >= @max_owned_organizations ->
        {:error, :org_limit_reached}

      reserved_handle?(username) ->
        {:error, :reserved_handle}

      permanently_reserved_handle?(username) ->
        {:error, :handle_permanently_reserved}

      match?(%User{}, get_user_by_username_ci(username)) ->
        {:error, :handle_taken}

      true ->
        Multi.new()
        |> Multi.insert(:organization, fn _ ->
          %User{}
          |> User.registration_changeset(
            %{
              "username" => username,
              "display_name" => display_name,
              "email" => email,
              "password" => password,
              "type" => :organization,
              "is_verified" => false,
              "country" => country,
              "representative_name" => owner.display_name || owner.username
            },
            hash_password: true
          )
          |> Ecto.Changeset.put_change(:type, :organization)
          |> Ecto.Changeset.put_change(:is_verified, false)
        end)
        |> Multi.update(:profiled_organization, fn %{organization: org} ->
          Ecto.Changeset.change(org,
            bio: String.trim(to_string(mission)),
            city_name: city_name,
            state: state,
            country: country,
            badge_type: badge_for_org_type(org_type),
            official_website: website,
            metadata:
              Map.merge(org.metadata || %{}, %{
                "org_type" => org_type,
                "mission" => mission,
                "created_by" => to_string(owner.id)
              })
          )
        end)
        |> Multi.insert(:membership, fn %{organization: org} ->
          %OrganizationMembership{}
          |> OrganizationMembership.changeset(%{
            user_id: owner.id,
            organization_id: org.id,
            role: :owner,
            status: :active
          })
        end)
        |> Repo.transaction()
        |> case do
          {:ok, %{profiled_organization: org, membership: membership}} -> {:ok, org, membership}
          {:error, _step, reason, _changes} -> {:error, reason}
        end
    end
  end

  defp badge_for_org_type(type) do
    case type do
      "news_organization" -> "journalist"
      "scholarly_institute" -> "scholar"
      _ -> "organization"
    end
  end

  @doc """
  Lists active organizations owned by a personal account.
  """
  def list_owned_active_organizations(user_id) do
    from(o in User,
      join: m in OrganizationMembership,
      on: m.organization_id == o.id,
      where:
        m.user_id == ^user_id and m.role == :owner and
          m.status in [:approved, :active] and o.type == :organization and
          o.is_active == true,
      order_by: [asc: o.display_name]
    )
    |> Repo.all()
  end

  def owned_active_organizations_count(user_id) do
    length(list_owned_active_organizations(user_id))
  end

  def reserved_handle?(username) when is_binary(username) do
    normalized = username |> String.trim() |> String.trim_leading("@") |> String.downcase()

    normalized in @reserved_handles or
      Enum.any?(@reserved_prefixes, &String.starts_with?(normalized, &1))
  end

  def reserved_handle?(_), do: false

  def permanently_reserved_handle?(username) when is_binary(username) do
    normalized = username |> String.trim() |> String.trim_leading("@") |> String.downcase()

    Repo.exists?(
      from(u in User,
        where:
          fragment("lower(?) = ?", u.username, ^normalized) and u.type == :organization and
            u.is_active == false
      )
    )
  end

  def permanently_reserved_handle?(_), do: false

  def get_user_by_username_ci(username) when is_binary(username) do
    normalized = username |> String.trim() |> String.trim_leading("@") |> String.downcase()

    Repo.one(from(u in User, where: fragment("lower(?) = ?", u.username, ^normalized), limit: 1))
  end

  @doc """
  Updates an organization profile including its @handle with anti-squatting checks.
  """
  def update_organization_profile(%User{type: :organization} = org, attrs) do
    requested_handle = attrs["username"] || attrs["handle"] || attrs[:username] || attrs[:handle]
    changeset = User.profile_changeset(org, attrs)
    current_handle = String.downcase(org.username)

    case normalize_requested_handle(requested_handle) do
      nil ->
        Repo.update(changeset)

      handle when handle == current_handle ->
        Repo.update(changeset)

      handle ->
        cond do
          reserved_handle?(handle) ->
            {:error, :reserved_handle}

          permanently_reserved_handle?(handle) ->
            {:error, :handle_permanently_reserved}

          handle_taken_by_other?(handle, org.id) ->
            {:error, :handle_taken}

          true ->
            changeset = Ecto.Changeset.put_change(changeset, :username, handle)

            if changeset.valid? do
              Repo.update(changeset)
            else
              {:error, changeset}
            end
        end
    end
  end

  defp handle_taken_by_other?(handle, org_id) do
    case get_user_by_username_ci(handle) do
      %User{id: id} -> id != org_id
      _ -> false
    end
  end

  defp normalize_requested_handle(nil), do: nil

  defp normalize_requested_handle(handle) do
    handle
    |> to_string()
    |> String.trim()
    |> String.trim_leading("@")
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9_]+/u, "_")
    |> String.trim("_")
    |> String.slice(0, 20)
    |> case do
      "" -> nil
      value -> value
    end
  end

  @doc """
  Soft-deletes an organization while permanently retaining its handle.
  Ownership must be checked by the caller/controller.
  """
  def soft_delete_organization(%User{type: :organization} = org) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Multi.new()
    |> Multi.update(
      :organization,
      Ecto.Changeset.change(org,
        is_active: false,
        metadata:
          Map.merge(org.metadata || %{}, %{
            "deleted_at" => DateTime.to_iso8601(now),
            "handle_locked" => true
          })
      )
    )
    |> Multi.update_all(
      :memberships,
      from(m in OrganizationMembership,
        where: m.organization_id == ^org.id and m.status in [:pending, :approved, :active],
        update: [set: [status: :removed, updated_at: ^now]]
      ),
      []
    )
    |> Repo.transaction()
    |> case do
      {:ok, %{organization: deleted}} -> {:ok, deleted}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  Finds a user by email or @handle and creates a pending membership (invitation).
  """
  def create_invite(org_id, identifier, role) do
    normalized = identifier |> to_string() |> String.trim()
    username = String.trim_leading(normalized, "@")
    role = to_string(role)

    if role not in ["admin", "contributor"] do
      {:error, :invalid_role}
    else
      user =
        Repo.get_by(User, email: normalized) ||
          Repo.get_by(User, username: username)

      case user do
        nil ->
          {:error, :user_not_found}

        user ->
          org = Repo.get!(User, org_id)
          attrs = %{organization_id: org_id, user_id: user.id, role: role, status: "pending"}

          # Wrap everything in a transaction to ensure database consistency
          Repo.transaction(fn ->
            case insert_or_update_invite(attrs) do
              {:ok, membership} ->
                # 1. Asynchronous Email Delivery
                Task.start(fn ->
                  recipient_name = Map.get(user, :display_name) || user.username
                  org_name = Map.get(org, :display_name) || org.username

                  OrganizationMailer.invite_notification_email(
                    user.email,
                    recipient_name,
                    org_name,
                    role
                  )
                  |> OrganizationMailer.deliver()
                end)

                # 2. Real-Time In-App WebSocket Broadcast
                # This targets the global channel topic for the explicit user account
                KollectiveWeb.Endpoint.broadcast!(
                  "users_socket:#{user.id}",
                  "new_invitation_received",
                  %{
                    id: membership.id,
                    org_name: org.display_name,
                    role: role
                  }
                )

                membership

              {:error, changeset} ->
                Repo.rollback(changeset)
            end
          end)
      end
    end
  end

  # Internal upsert database abstraction
  defp insert_or_update_invite(attrs) do
    %OrganizationMembership{}
    |> OrganizationMembership.changeset(attrs)
    |> Repo.insert(
      on_conflict: {:replace, [:role, :status, :updated_at]},
      conflict_target: [:user_id, :organization_id],
      returning: true
    )
  end

  @doc """
  Resends an invitation notification to the invited user.
  """
  def resend_invite(org_id, invite_id) do
    case Repo.get_by(OrganizationMembership, id: invite_id) do
      nil ->
        {:error, :invalid_invite}

      membership when membership.organization_id != org_id ->
        {:error, :unauthorized}

      membership ->
        %{
          user_id: membership.user_id,
          organization_id: membership.organization_id,
          action: "invite"
        }
        |> OrgNotificationWorker.new()
        |> Oban.insert!()

        {:ok, membership}
    end
  end

  @doc """
  Removes a membership invitation.
  """
  def remove_invite(org_id, invite_id) do
    case Repo.get_by(OrganizationMembership, id: invite_id) do
      nil ->
        {:error, :invalid_invite}

      membership when membership.organization_id != org_id ->
        {:error, :unauthorized}

      membership ->
        membership
        |> OrganizationMembership.changeset(%{status: :removed})
        |> Repo.update()
    end
  end

  @doc """
  Lists all pending invitations for a specific user.
  Applies the same expiration cutoff safety when users inspect their personal invitation list.
  """
  def list_pending_invitations(user_id) do
    cutoff_time = DateTime.utc_now() |> DateTime.add(-@invite_expiry_days, :day)

    OrganizationMembership
    |> where([m], m.user_id == ^user_id and m.status == :pending)
    # <-- Active comparison guard
    |> where([m], m.inserted_at > ^cutoff_time)
    |> preload([:organization])
    |> Repo.all()
  end

  @doc """
  Filters memberships to only include pending items created within the last 7 days.
  """
  def list_pending_org_invites(org_id) do
    cutoff_time = DateTime.utc_now() |> DateTime.add(-@invite_expiry_days, :day)

    OrganizationMembership
    |> where([m], m.organization_id == ^org_id and m.status == :pending)
    # Ecto date comparison logic: inserted_at must be strictly greater than our cutoff_time
    |> where([m], m.inserted_at > ^cutoff_time)
    |> preload([:user])
    |> Repo.all()
  end

  @doc """
  Accepts a pending invitation by switching its status to approved.
  """
  def accept_invitation(user_id, membership_id) do
    cutoff_time = DateTime.utc_now() |> DateTime.add(-@invite_expiry_days, :day)

    # Query ensures an invitation cannot be grabbed if it falls older than the cutoff threshold
    query =
      from m in OrganizationMembership,
        where: m.id == ^membership_id and m.user_id == ^user_id and m.status == :pending,
        where: m.inserted_at > ^cutoff_time

    case Repo.one(query) do
      nil ->
        # If the record is missing or expired, reject cleanly
        {:error, :not_found}

      membership ->
        membership
        |> Ecto.Changeset.change(%{status: :approved})
        |> Repo.update()
    end
  end

  @doc """
  Declines an invitation by removing the pending membership record entirely.
  """
  def decline_invitation(user_id, membership_id) do
    case Repo.get_by(OrganizationMembership,
           id: membership_id,
           user_id: user_id,
           status: :pending
         ) do
      nil ->
        {:error, :not_found}

      membership ->
        Repo.delete(membership)
    end
  end

  @doc """
  Transfers ownership of an organization from current owner to a new owner atomically.
  """
  def transfer_ownership(org_id, current_owner_id, new_owner_id) do
    Multi.new()
    |> Multi.update_all(:demote_old, update_role_query(org_id, current_owner_id, :admin), [])
    |> Multi.update_all(:promote_new, update_role_query(org_id, new_owner_id, :owner), [])
    |> Repo.transaction()
  end

  @doc """
  Builds an update query for changing an organization member's role.
  """
  def update_role_query(org_id, user_id, new_role) do
    role_atom =
      cond do
        is_atom(new_role) -> new_role
        is_binary(new_role) -> String.to_existing_atom(new_role)
        true -> new_role
      end

    from(m in OrganizationMembership,
      where: m.organization_id == ^org_id and m.user_id == ^user_id,
      update: [set: [role: ^role_atom]]
    )
  end

  @doc """
  Checks if a user is an approved owner of the specified organization.
  """
  def is_owner?(org_id, user_id) do
    Repo.exists?(
      from(m in OrganizationMembership,
        where:
          m.organization_id == ^org_id and m.user_id == ^user_id and m.role == :owner and
            m.status in [:approved, :active]
      )
    )
  end

  @doc """
  Gets an organization membership for a given user ID and organization ID.
  """
  def get_organization_membership_by_user(user_id, org_id) do
    Repo.get_by(OrganizationMembership, user_id: user_id, organization_id: org_id)
  end

  @doc """
  Counts the number of approved owners in an organization.
  """
  def count_organization_owners(org_id) do
    Repo.one(
      from(m in OrganizationMembership,
        where:
          m.organization_id == ^org_id and m.role == :owner and m.status in [:approved, :active],
        select: count(m.id)
      )
    ) || 0
  end

  @doc """
  Counts approved owner/admin-level members. Used to protect the last
  administrative account from being removed.
  """
  def count_organization_admins(org_id) do
    Repo.one(
      from(m in OrganizationMembership,
        where:
          m.organization_id == ^org_id and m.role in [:owner, :admin] and
            m.status in [:approved, :active],
        select: count(m.id)
      )
    ) || 0
  end

  @doc """
  Updates an organization membership record.
  """
  def update_organization_membership(%OrganizationMembership{} = membership, attrs) do
    membership
    |> OrganizationMembership.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  Returns a paginated list of audit logs for a specific organization.
  """
  def list_audit_logs(org_id, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    offset = Keyword.get(opts, :offset, 0)

    AuditLog
    |> where([a], a.organization_id == ^org_id)
    # Newest events first
    |> order_by([a], desc: a.inserted_at)
    |> limit(^limit)
    |> offset(^offset)
    # Preload the human who took the action
    |> preload([:actor])
    |> Repo.all()
  end

  @doc """
  Lists all active members belonging to a specific organization.
  """
  def list_active_members(org_id) do
    OrganizationMembership
    |> where([m], m.organization_id == ^org_id and m.status in [:approved, :active])
    # Preload human account data for React to render names
    |> preload([:user])
    |> Repo.all()
  end

  def remove_member(org_id, target_user_id, actor_id) do
    membership =
      Repo.get_by(OrganizationMembership, organization_id: org_id, user_id: target_user_id)

    cond do
      is_nil(membership) ->
        {:error, :not_found}

      membership.role in [:owner, "owner"] ->
        # Absolute owners must transfer ownership first
        {:error, :cannot_remove_owner}

      membership.role in [:admin, "admin"] and count_organization_admins(org_id) <= 1 ->
        {:error, :cannot_remove_last_admin}

      true ->
        Ecto.Multi.new()
        # 1. Delete the membership (or turn status to "terminated")
        |> Ecto.Multi.delete(:kick_member, membership)
        # 2. Append an Audit Track for compliance
        |> Ecto.Multi.insert(:audit_logging, fn _changes ->
          %AuditLog{}
          |> AuditLog.changeset(%{
            action: "member_removed",
            target_type: "User",
            target_id: target_user_id,
            actor_id: actor_id,
            organization_id: org_id,
            metadata: %{prior_role: membership.role}
          })
        end)
        |> Repo.transaction()
    end
  end

  @doc """
  Deletes an organization and automatically purges all related histories
  (memberships, posts, audit logs) via cascading database constraints.
  """
  def delete_organization(org_id) do
    case Repo.get(User, org_id) do
      nil ->
        {:error, :not_found}

      %User{} = org ->
        Multi.new()
        |> Multi.delete_all(
          :purge_posts,
          from(p in Kollective.Posts.Post, where: p.organization_id == ^org.id)
        )
        |> Multi.delete(:delete_org, org)
        |> Repo.transaction()
        |> case do
          {:ok, %{delete_org: deleted_org}} ->
            {:ok, deleted_org}

          {:error, _step, error, _changes} ->
            {:error, error}
        end
    end
  end

  @doc """
  Fetches an active or approved membership for a user in an organization with preloaded organization.
  """
  def get_active_membership(user_id, org_id) do
    with {:ok, valid_user_id} <- Ecto.ULID.cast(user_id),
         {:ok, valid_org_id} <- Ecto.ULID.cast(org_id) do
      cache_key = "membership:#{valid_user_id}:#{valid_org_id}"

      case Cachex.get(:kollective_cache, cache_key) do
        {:ok, %OrganizationMembership{} = membership} ->
          membership

        _ ->
          case Repo.one(
                 from(
                   m in OrganizationMembership,
                   where: m.user_id == ^valid_user_id and m.organization_id == ^valid_org_id,
                   where: m.status in [:approved, :active]
                 )
               ) do
            nil ->
              nil

            %OrganizationMembership{} = membership ->
              loaded = Repo.preload(membership, :organization)
              Cachex.put(:kollective_cache, cache_key, loaded)
              loaded
          end
      end
    else
      _ -> nil
    end
  end

  @doc """
  Returns a list of fine-grained string permissions based on the membership role.
  """
  def permissions_for_role(role) when role in [:owner, "owner"],
    do: ["posts:create", "posts:publish", "team:manage", "billing:manage"]

  def permissions_for_role(role)
      when role in [:admin, "admin", "lead organizer", "Lead Organizer"],
      do: ["posts:create", "posts:publish", "team:manage"]

  def permissions_for_role(role) when role in [:editor, "editor", "Editor"],
    do: ["posts:create", "posts:publish"]

  def permissions_for_role(role) when role in [:contributor, "contributor", "Contributor"],
    do: ["posts:create"]

  def permissions_for_role(_), do: []

  @doc """
  Fetches all active organization memberships for a specific user.
  Preloads the associated organization user record in a single optimized query.
  """
  def list_active_memberships(user_id) do
    from(m in OrganizationMembership,
      where: m.user_id == ^user_id and m.status in [:active, :approved],
      # 🚀 Preloads the organization profile details efficiently
      preload: [:organization]
    )
    # Executed against your database repo
    |> Repo.all()
  end
end
