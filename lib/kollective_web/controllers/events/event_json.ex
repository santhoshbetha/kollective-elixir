# lib/kollective_web/controllers/event_json.ex
defmodule KollectiveWeb.EventJSON do
  alias KollectiveWeb.PoliticalDistrictJSON

  def index(%{events: events}) do
    %{data: for(event <- events, do: data(event))}
  end

  def show(%{event: event}) do
    %{data: data(event)}
  end

  def data(event) do
    # ✅ HIGH-PERFORMANCE SYNC: Automatically resolve absolute R2 CDN url paths
    banner =
      cond do
        event.banner_url ->
          Kollective.Media.EventBanner.url({event.banner_url, event}, :original)

        fallback = Kollective.Events.EventHelpers.get_banner_url(event) ->
          fallback

        true ->
          default_banner()
      end

    join_state = Map.get(event, :join_state, nil)

    map = %{
      id: event.id,
      title: event.title,
      description: event.description,
      category: event.category || "standard",
      format: format_label(event.participation_format),
      participation_format: event.participation_format || "in_person",
      start_time: event.start_time,
      end_time: event.end_time,
      date: format_event_date(event.start_time),
      displayDate: format_display_date(event.start_time, event.end_time),
      time: format_event_time(event.start_time, event.end_time),
      timezone: event.timezone,
      status: event.event_status,
      metadata: event.metadata || %{},
      campaign_id: Map.get(event.metadata || %{}, "campaign_id"),
      issue_category: Map.get(event.metadata || %{}, "issue_category"),
      custom_category: Map.get(event.metadata || %{}, "custom_category"),
      supporter_goal: Map.get(event.metadata || %{}, "supporter_goal"),
      target_scope: scope_key(event.target_scope),
      scope: scope_label(event.target_scope),

      # Visuals
      image: banner,
      banner_url: banner,
      logo_url: event.logo_url,

      # Engagement & Capacity
      participants_count: event.participants_count,
      attendeesCount: event.participants_count,
      interestedCount: Map.get(event, :interested_count, 0) || 0,
      comments_count: event.comments_count,
      capacity: get_capacity(event.metadata),
      isAttending: Map.get(event, :is_attending, false) || join_state in ["accepted", "joined"],
      is_attending: Map.get(event, :is_attending, false) || join_state in ["accepted", "joined"],
      isInterested: Map.get(event, :is_interested, false) || join_state == "interested",
      is_interested: Map.get(event, :is_interested, false) || join_state == "interested",

      # Location string convenience and preloaded structured geography
      location_name: event.location_name,
      venue_name: event.location_name,
      location_string: format_location_string(event),
      address: event.street,
      latitude: event.latitude,
      longitude: event.longitude,
      origin_state: event.origin_state,
      state: event.origin_state,
      city: event.city_name || city_name(event.origin_city),
      city_name: event.city_name || city_name(event.origin_city),
      country: event.origin_country,
      country_code: event.origin_country,
      street: event.street,
      is_online: online_event?(event),
      stream_url: event.location_url,
      location_url: event.location_url,
      organization_id: event.organization_id,
      host_type: if(event.organization_id, do: "organization", else: "individual"),
      location: %{
        name: event.location_name,
        venue_name: event.location_name,
        city: event.city_name || city_name(event.origin_city),
        address: event.street,
        street: event.street,
        state: event.origin_state,
        country: event.origin_country,
        is_online: online_event?(event),
        stream_url: event.location_url,
        # Recursive District Stack (National > State > Local)
        district_l1: PoliticalDistrictJSON.data(event.origin_district_l1),
        district_l2: PoliticalDistrictJSON.data(event.origin_district_l2),
        district_l3: PoliticalDistrictJSON.data(event.origin_district_l3)
      },
      # Author/Candidate Info
      organizer: serialize_organizer(event.user),
      created_by: event.created_by,
      user_id: event.created_by,
      inserted_at: event.inserted_at
    }

    if join_state do
      Map.put(map, :join_state, join_state)
    else
      map
    end
  end

  defp format_label("in_person"), do: "In-Person"
  defp format_label("online_virtual"), do: "Online"
  defp format_label("hybrid"), do: "Hybrid"
  defp format_label(other) when is_binary(other), do: other
  defp format_label(_), do: "In-Person"

  defp online_event?(event) do
    String.downcase(to_string(event.participation_format || "")) in [
      "online",
      "online_virtual",
      "virtual"
    ]
  end

  defp scope_key(scope) when scope in [:state, "state"], do: "state"
  defp scope_key(scope) when scope in [:country, "country"], do: "national"
  defp scope_key(scope) when scope in [:world, "world"], do: "national"
  defp scope_key(_), do: "local"

  defp scope_label(scope) when scope in [:state, "state"], do: "State"
  defp scope_label(scope) when scope in [:country, "country", :world, "world"], do: "National"
  defp scope_label(_), do: "Local"

  defp format_event_date(%DateTime{} = dt) do
    Calendar.strftime(dt, "%b %-d, %Y")
  end

  defp format_event_date(_), do: nil

  defp format_display_date(%DateTime{} = start_dt, end_dt) do
    date_part = Calendar.strftime(start_dt, "%A, %b %-d")
    time_part = format_event_time(start_dt, end_dt)
    if time_part, do: "#{date_part} • #{time_part}", else: date_part
  end

  defp format_display_date(_, _), do: nil

  defp format_event_time(%DateTime{} = start_dt, %DateTime{} = end_dt) do
    "#{Calendar.strftime(start_dt, "%H:%M")} - #{Calendar.strftime(end_dt, "%H:%M")}"
  end

  defp format_event_time(%DateTime{} = start_dt, _) do
    Calendar.strftime(start_dt, "%H:%M")
  end

  defp format_event_time(_, _), do: nil

  defp get_capacity(%{"max_participants" => max}) when is_integer(max), do: max
  defp get_capacity(%{max_participants: max}) when is_integer(max), do: max
  defp get_capacity(_), do: nil

  defp format_location_string(event) do
    cond do
      online_event?(event) ->
        event.location_url || "Online"

      true ->
        parts =
          [
            event.location_name,
            event.street,
            event.city_name,
            city_name(event.origin_city),
            event.origin_state,
            event.origin_country
          ]
          |> Enum.reject(fn value -> is_nil(value) or String.trim(to_string(value)) == "" end)
          |> Enum.map(&to_string/1)
          |> Enum.uniq()

        case parts do
          [] -> "Location TBA"
          values -> Enum.join(values, ", ")
        end
    end
  end

  defp serialize_organizer(%Kollective.Accounts.User{} = user) do
    %{
      id: user.id,
      username: user.username,
      is_verified: user.is_verified
    }
  end

  defp serialize_organizer(_), do: nil

  # Helper: Handles the case where the association is fully preloaded and loaded
  defp city_name(%Kollective.Locations.City{} = city), do: city.name

  # Helper: Fallback if no city is assigned (null) or if it wasn't preloaded
  defp city_name(_), do: nil

  defp default_banner, do: "https://media.kollective.app"

  @doc """
  Serializes a single participant preview for faces row widgets.
  """
  def simple_participant(%{user: %{id: id, username: username} = user}) do
    avatar =
      KollectiveWeb.AccountJSON.resolve_avatar(user)

    %{
      id: id,
      username: username,
      avatar_url: avatar
    }
  end

  def simple_participant(_), do: nil

  @doc """
  Serializes an event with social context (attendee preview and friends attending).
  """
  def event_with_social_context(event, attendee_preview, friends_going) do
    %{
      event: data(event),
      attendee_preview: Enum.map(attendee_preview, &simple_participant/1),
      friends_attending: Enum.map(friends_going, &simple_participant/1)
    }
  end

  @doc """
  Serializes a list of accepted participants for the event roster.
  """
  def participant_users(users) when is_list(users) do
    Enum.map(users, &participant_user/1)
  end

  def participant_user(user) do
    avatar =
      KollectiveWeb.AccountJSON.resolve_avatar(user)

    %{
      id: user.id,
      username: user.username,
      display_name: user.display_name,
      avatar_url: avatar
    }
  end

  @doc """
  Serializes a list of collective actions for the Organize Action grid.
  """
  def actions(actions) when is_list(actions) do
    Enum.map(actions, &action_item/1)
  end

  def action_item(item) do
    type_str =
      case item.category do
        "protest" ->
          "Protest"

        "town_hall" ->
          "Town Hall"

        "rally" ->
          "Rally"

        "meeting" ->
          "Meeting"

        other when is_binary(other) ->
          other
          |> String.replace("_", " ")
          |> String.split()
          |> Enum.map(&String.capitalize/1)
          |> Enum.join(" ")

        _ ->
          "Action"
      end

    formatted_time =
      cond do
        item.start_time && item.end_time ->
          start_date = Calendar.strftime(item.start_time, "%b %d")
          start_time = Calendar.strftime(item.start_time, "%I:%M %p")
          end_date = Calendar.strftime(item.end_time, "%b %d")
          end_time = Calendar.strftime(item.end_time, "%I:%M %p")

          if start_date == end_date do
            "#{start_date} • #{start_time} – #{end_time}"
          else
            "#{start_date}, #{start_time} – #{end_date}, #{end_time}"
          end

        item.start_time ->
          date_part = Calendar.strftime(item.start_time, "%b %d")
          time_part = Calendar.strftime(item.start_time, "%I:%M %p")
          "#{date_part} • #{time_part}"

        true ->
          "TBD"
      end

    location_str = format_location_string(item)

    organizer_name =
      cond do
        Ecto.assoc_loaded?(item.organization) && item.organization &&
            (item.organization.display_name || item.organization.username) ->
          item.organization.display_name || item.organization.username

        Ecto.assoc_loaded?(item.user) && item.user &&
            (item.user.display_name || item.user.username) ->
          item.user.display_name || item.user.username

        true ->
          "Organizer"
      end

    scope_str =
      case item.target_scope do
        s when s in [:local, "local"] -> "Local"
        s when s in [:state, "state"] -> "State"
        s when s in [:world, "world", :country, "country"] -> "National"
        _ -> "Local"
      end

    meta = item.metadata || %{}

    %{
      id: to_string(item.id),
      title: item.title,
      name: item.title,
      description: item.description,
      demand: Map.get(meta, "demand"),
      issue_category: Map.get(meta, "issue_category"),
      issueCategory: Map.get(meta, "issue_category"),
      custom_issue_category: Map.get(meta, "custom_issue_category"),
      target_state: Map.get(meta, "target_state"),
      target_district: Map.get(meta, "target_district"),
      supporter_goal: Map.get(meta, "supporter_goal") || 100,
      supporterGoal: Map.get(meta, "supporter_goal") || 100,
      supporters_count:
        Map.get(item, :supporters_count) || Map.get(item, :participants_count) || 0,
      interested_count: Map.get(item, :interested_count) || 0,
      civic_discussion: Map.get(meta, "civic_discussion", true),
      target_official: Map.get(meta, "target_official"),
      campaign_id: Map.get(meta, "campaign_id"),
      metadata: meta,
      category: item.category,
      type: type_str,
      time: formatted_time,
      location: location_str,
      origin_state: item.origin_state,
      origin_country: item.origin_country,
      city_name: item.city_name,
      origin_district_l1: item.origin_district_l1,
      origin_district_l2: item.origin_district_l2,
      origin_district_l3: item.origin_district_l3,
      venue: item.location_name,
      address: item.street,
      location_name: item.location_name,
      location_url: item.location_url,
      meetingLink: item.location_url,
      scope: scope_str,
      geography: scope_str,
      target_scope: to_string(item.target_scope || "local"),
      participation_format: item.participation_format,
      start_time:
        if(item.start_time,
          do: Calendar.strftime(item.start_time, "%Y-%m-%dT%H:%M:%SZ"),
          else: nil
        ),
      end_time:
        if(item.end_time,
          do: Calendar.strftime(item.end_time, "%Y-%m-%dT%H:%M:%SZ"),
          else: nil
        ),
      created_by: item.created_by,
      creator_id: item.created_by,
      creatorId: item.created_by,
      inserted_at:
        (item.inserted_at &&
           Calendar.strftime(item.inserted_at, "%Y-%m-%dT%H:%M:%SZ")) || nil,
      participants_count: item.participants_count,
      attendeesCount: item.participants_count,
      is_official: not is_nil(item.organization_id),
      initiator: (Ecto.assoc_loaded?(item.user) && item.user && item.user.username) || nil,
      organizer: organizer_name,
      author: action_actor(item),
      organization: action_organization(item),
      user_rsvp_status: Map.get(item, :join_state) || nil,
      rsvp: Map.get(item, :join_state) || "None"
    }
  end

  defp action_actor(item) do
    cond do
      Ecto.assoc_loaded?(item.organization) && item.organization ->
        actor_map(item.organization, "organization")

      Ecto.assoc_loaded?(item.user) && item.user ->
        actor_map(item.user, to_string(Map.get(item.user, :type) || :citizen))

      true ->
        nil
    end
  end

  defp action_organization(item) do
    if Ecto.assoc_loaded?(item.organization) && item.organization do
      actor_map(item.organization, "organization")
    else
      nil
    end
  end

  defp actor_map(actor, type) do
    avatar = Map.get(actor, :avatar_url) || "/default-avatar.jpg"

    %{
      id: to_string(Map.get(actor, :id)),
      name: Map.get(actor, :display_name) || Map.get(actor, :name) || Map.get(actor, :username),
      username: Map.get(actor, :username),
      handle: "@#{Map.get(actor, :username)}",
      avatar: avatar,
      avatar_url: avatar,
      type: type,
      badge_type: Map.get(actor, :badge_type),
      city_name: Map.get(actor, :city_name),
      state: Map.get(actor, :state),
      district_l1_id: Map.get(actor, :district_l1_id),
      district_l2_id: Map.get(actor, :district_l2_id),
      district_l3_id: Map.get(actor, :district_l3_id),
      professional_credentials: Map.get(actor, :professional_credentials),
      verified_title: Map.get(actor, :verified_title)
    }
  end

  @doc """
  Serializes newly created action summary data.
  """
  def action_data(action) do
    action_item(action)
  end

  @doc """
  Serializes a single pending participation request row from the database.
  """
  def participation_request(%{request: request, for: reading_user}) do
    %{
      id: to_string(request.id),

      # 1. Nest the requester's user profile using your optimized AccountJSON
      account: KollectiveWeb.AccountJSON.show(%{user: request.user, for: reading_user}),
      type: "participation_request",
      # Maps directly to your local status strings ("pending", "accepted")
      state: request.status || "pending",

      # Standard international ISO timestamp format string
      created_at: Calendar.strftime(request.inserted_at, "%Y-%m-%dT%H:%M:%SZ")
    }
  end

  @doc """
  Serializes a list of pending attendance request records for the administrator panel grid.
  """
  def participation_requests(%{requests: requests} = opts) do
    # Standard Elixir collection mapping pass instead of an expensive, nested macro loop
    Enum.map(requests, fn request ->
      participation_request(Map.put(opts, :request, request))
    end)
  end
end
