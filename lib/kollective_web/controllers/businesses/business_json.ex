defmodule KollectiveWeb.BusinessJSON do
  @moduledoc """
  JSON serializer for businesses and business proposals.
  Integrated with async processing state indicators.
  """

  alias KollectiveWeb.AccountJSON

  def show(%{business: business}) do
    %{status: "success", data: data(business)}
  end

  def index(%{businesses: items}), do: index(items)

  def index(items) when is_list(items) do
    Enum.map(items, &list_item/1)
  end

  def leaderboard(%{top_ideas: top_ideas}), do: leaderboard(top_ideas)

  def leaderboard(top_ideas) when is_list(top_ideas) do
    Enum.map(top_ideas, &leaderboard_item/1)
  end

  def registration_data(business) do
    meta = business.metadata || %{}
    is_processed = Map.get(business, :is_image_processed, false)

    %{
      id: to_string(business.id),
      name: business.name,
      description: business.description,
      category: business.category,
      sub_category: business.sub_category,
      legal_structure: business.legal_structure,
      address: business.address,
      city: business.city,
      state: business.state,
      zip: business.zip,
      country: business.country,
      email: business.email,
      phone: business.phone,
      website: business.website,
      year_established: business.year_established,
      employees:
        Map.get(meta, "employee_range") ||
          if(business.number_of_employees,
            do: to_string(business.number_of_employees),
            else: "1-5"
          ),
      business_hours: Map.get(meta, "business_hours", "9:00 AM - 5:00 PM"),
      hours: Map.get(meta, "business_hours") || Map.get(meta, "hours", "9:00 AM - 5:00 PM"),
      profile_image_url: business.profile_image_url,
      image: business.profile_image_url,
      images: Map.get(meta, "images") || Map.get(meta, "gallery") || [],
      gallery: Map.get(meta, "gallery") || Map.get(meta, "images") || [],
      # 🚀 ASYNC PRELOAD INTEGRATION: Injects the image optimization flag
      is_image_processed: is_processed,
      services: Map.get(meta, "services", []),
      tags: Map.get(meta, "tags", [])
    }
  end

  def proposal_data(proposal) do
    meta = proposal.metadata || %{}
    funding = Map.get(meta, "funding_data", %{})
    money_req = Map.get(funding, "money_required") || Map.get(funding, "fundingGoal") || 0
    min_inv = Map.get(funding, "minimum_amount") || Map.get(funding, "minInvest") || 0
    max_inv = Map.get(funding, "maximum_amount") || Map.get(funding, "maxInvest") || 0
    is_processed = Map.get(proposal, :is_image_processed, false)

    %{
      id: to_string(proposal.id),
      user_id: if(proposal.user_id, do: to_string(proposal.user_id), else: nil),
      name: proposal.name,
      title: proposal.name,
      description: proposal.description,
      category: proposal.category,
      sub_category: proposal.sub_category,
      location: proposal.city || proposal.address || proposal.district_l1 || "Local District",
      address: proposal.address,
      city: proposal.city,
      state: proposal.state,
      image: proposal.profile_image_url,
      profile_image_url: proposal.profile_image_url,
      is_image_processed: is_processed,
      tags: Map.get(meta, "tags") || Map.get(meta, "looking_for") || [],
      looking_for: Map.get(meta, "looking_for") || Map.get(meta, "tags") || [],
      cooperative: true,
      legal_structure: proposal.legal_structure,
      upvotes_count: proposal.upvotes_count || 0,
      endorsements_count: proposal.upvotes_count || 0,
      endorsement_count: proposal.upvotes_count || 0,
      endorsed_by_me: Map.get(proposal, :endorsed_by_me, false),
      endorsement_threshold: endorsement_threshold(proposal),
      quorum_reached: (proposal.upvotes_count || 0) >= endorsement_threshold(proposal),
      looking_for_text:
        strategy_text(meta, "looking_for_text") || strategy_text(meta, "looking_for"),
      implementation_strategy: strategy_text(meta, "implementation_strategy"),
      community_need: strategy_text(meta, "community_need"),
      project_milestones: strategy_text(meta, "project_milestones"),
      cooperative_model: strategy_text(meta, "cooperative_model"),
      governance_model: strategy_text(meta, "governance_model"),
      decision_model: strategy_text(meta, "decision_model"),
      status: Map.get(funding, "status", "New"),
      fundingGoal: money_req,
      money_required: money_req,
      minInvest: min_inv,
      maxInvest: max_inv,
      percent: Map.get(funding, "percent", 0),
      daysLeft: Map.get(funding, "daysLeft", 45),
      participants: Map.get(funding, "participants", "0 Members"),
      funding_details: funding,
      funding_data: funding,
      owner: serialize_owner(proposal),
      owner_name: serialize_owner_name(proposal),
      ownerAvatar: serialize_owner_avatar(proposal),
      owner_avatar: serialize_owner_avatar(proposal)
    }
  end

  def list_item(item) do
    meta = item.metadata || %{}
    funding = Map.get(meta, "funding_data", %{})
    money_req = Map.get(funding, "money_required") || Map.get(funding, "fundingGoal") || 0
    min_inv = Map.get(funding, "minimum_amount") || Map.get(funding, "minInvest") || 0
    max_inv = Map.get(funding, "maximum_amount") || Map.get(funding, "maxInvest") || 0
    is_processed = Map.get(item, :is_image_processed, false)
    coords = unpack_coordinates(item.location)

    %{
      id: to_string(item.id),
      user_id: if(item.user_id, do: to_string(item.user_id), else: nil),
      name: item.name,
      title: item.name,
      description: item.description,
      latitude: if(coords, do: coords.latitude, else: nil),
      longitude: if(coords, do: coords.longitude, else: nil),
      category: item.category,
      sub_category: item.sub_category,
      type: item.type,
      legal_structure: item.legal_structure,
      cooperative: cooperative_owner?(item),
      verification_status: item.verification_status,
      verified: item.verification_status == "verified",
      open: true,
      upvotes_count: item.upvotes_count || 0,
      endorsements_count: item.upvotes_count || 0,
      endorsement_count: item.upvotes_count || 0,
      endorsed_by_me: Map.get(item, :endorsed_by_me, false),
      endorsement_threshold: endorsement_threshold(item),
      quorum_reached: (item.upvotes_count || 0) >= endorsement_threshold(item),
      rating: Map.get(meta, "rating", 5.0),
      reviewsCount: Map.get(meta, "reviews_count", 0),
      image: item.profile_image_url,
      profile_image_url: item.profile_image_url,
      images: Map.get(meta, "images") || Map.get(meta, "gallery") || [],
      gallery: Map.get(meta, "gallery") || Map.get(meta, "images") || [],
      # 🚀 ASYNC PRELOAD INTEGRATION: Injects the image optimization flag
      is_image_processed: is_processed,
      address: item.address,
      city: item.city,
      state: item.state,
      zip: item.zip,
      phone: item.phone,
      email: item.email,
      website: item.website,
      hours: Map.get(meta, "business_hours") || Map.get(meta, "hours", "9:00 AM - 5:00 PM"),
      established: item.year_established,
      year_established: item.year_established,
      employees:
        Map.get(meta, "employee_range") ||
          if(item.number_of_employees, do: to_string(item.number_of_employees), else: "1-5"),
      services: Map.get(meta, "services", []),
      tags: Map.get(meta, "tags", []),
      status: Map.get(funding, "status", "New"),
      fundingGoal: money_req,
      money_required: money_req,
      minInvest: min_inv,
      maxInvest: max_inv,
      percent: Map.get(funding, "percent", 0),
      daysLeft: Map.get(funding, "daysLeft", 45),
      participants: Map.get(funding, "participants", "0 Members"),
      funding_details: funding,
      inserted_at: format_datetime(item.inserted_at),
      owner: serialize_owner(item),
      owner_name: serialize_owner_name(item),
      ownerAvatar: serialize_owner_avatar(item)
    }
  end

  def leaderboard_item(idea) do
    _meta = idea.metadata || %{}

    %{
      id: to_string(idea.id),
      name: idea.name,
      title: idea.name,
      slug: Map.get(idea, :slug),
      bio: Map.get(idea, :bio) || Map.get(idea, :description),
      category: idea.category,
      sub_category: idea.sub_category,
      type: idea.type,
      verification_status: idea.verification_status,
      upvotes_count: idea.upvotes_count,
      inserted_at: format_datetime(idea.inserted_at),
      owner: serialize_owner(idea),
      owner_name: serialize_owner_name(idea),
      ownerAvatar: serialize_owner_avatar(idea)
    }
  end

  def data(item) do
    meta = item.metadata || %{}
    funding = Map.get(meta, "funding_data", %{})
    money_req = Map.get(funding, "money_required") || Map.get(funding, "fundingGoal") || 0
    min_inv = Map.get(funding, "minimum_amount") || Map.get(funding, "minInvest") || 0
    max_inv = Map.get(funding, "maximum_amount") || Map.get(funding, "maxInvest") || 0
    is_processed = Map.get(item, :is_image_processed, false)

    %{
      id: to_string(item.id),
      user_id: if(item.user_id, do: to_string(item.user_id), else: nil),
      name: item.name,
      title: item.name,
      description: item.description,
      type: item.type,
      category: item.category,
      sub_category: item.sub_category,
      verification_status: item.verification_status,
      verified: item.verification_status == "verified",
      open: true,
      upvotes_count: item.upvotes_count,
      endorsements_count: item.upvotes_count || 0,
      endorsement_count: item.upvotes_count || 0,
      endorsed_by_me: Map.get(item, :endorsed_by_me, false),
      endorsement_threshold: endorsement_threshold(item),
      quorum_reached: (item.upvotes_count || 0) >= endorsement_threshold(item),
      comments_count: item.comments_count,
      inserted_at: format_datetime(item.inserted_at),
      legal_structure: item.legal_structure,
      business_hours:
        Map.get(meta, "business_hours") || Map.get(meta, "hours", "9:00 AM - 5:00 PM"),
      hours: Map.get(meta, "business_hours") || Map.get(meta, "hours", "9:00 AM - 5:00 PM"),
      image: item.profile_image_url,
      profile_image_url: item.profile_image_url,
      images: Map.get(meta, "images") || Map.get(meta, "gallery") || [],
      gallery: Map.get(meta, "gallery") || Map.get(meta, "images") || [],
      # 🚀 ASYNC PRELOAD INTEGRATION: Injects the image optimization flag
      is_image_processed: is_processed,
      rating: Map.get(meta, "rating", 5.0),
      reviewsCount: Map.get(meta, "reviews_count", 0),
      established: item.year_established,
      year_established: item.year_established,
      employees:
        Map.get(meta, "employee_range") ||
          if(item.number_of_employees, do: to_string(item.number_of_employees), else: "1-5"),
      services: Map.get(meta, "services", []),
      tags: Map.get(meta, "tags", []),
      looking_for: Map.get(meta, "looking_for") || Map.get(meta, "tags") || [],
      looking_for_text:
        strategy_text(meta, "looking_for_text") || strategy_text(meta, "looking_for"),
      implementation_strategy: strategy_text(meta, "implementation_strategy"),
      community_need: strategy_text(meta, "community_need"),
      project_milestones: strategy_text(meta, "project_milestones"),
      cooperative_model: strategy_text(meta, "cooperative_model"),
      governance_model: strategy_text(meta, "governance_model"),
      decision_model: strategy_text(meta, "decision_model"),
      address: item.address,
      city: item.city,
      state: item.state,
      zip: item.zip,
      country: item.country,
      phone: item.phone,
      email: item.email,
      website: item.website,
      location: item.city || item.address || item.district_l1 || "Local District",
      contact: contact_details(item),
      contact_details: contact_details(item),
      metrics: corporate_details(item),
      corporate_details: corporate_details(item),
      status: Map.get(funding, "status", "New"),
      fundingGoal: money_req,
      money_required: money_req,
      minInvest: min_inv,
      maxInvest: max_inv,
      percent: Map.get(funding, "percent", 0),
      daysLeft: Map.get(funding, "daysLeft", 45),
      participants: Map.get(funding, "participants", "0 Members"),
      funding_details: funding,
      additional_metadata: Map.delete(meta, "funding_data"),
      metadata: meta,
      geography: %{
        district_l1: item.district_l1,
        district_l2: item.district_l2,
        district_l3: item.district_l3,
        coordinates: unpack_coordinates(item.location)
      },
      district_l1: item.district_l1,
      district_l2: item.district_l2,
      district_l3: item.district_l3,
      owner: serialize_owner_name(item) || "community_member",
      owner_info: serialize_owner(item),
      owner_name: serialize_owner_name(item),
      ownerAvatar: serialize_owner_avatar(item),
      owner_avatar: serialize_owner_avatar(item)
    }
  end

  # Safely reads a strategic proposal metadata string without leaking lists/maps
  # into the JSON payload (the frontend renders these inside <p> blocks).
  defp strategy_text(meta, key) when is_map(meta) do
    case Map.get(meta, key) do
      value when is_binary(value) ->
        trimmed = String.trim(value)
        if trimmed == "", do: nil, else: trimmed

      value when is_list(value) ->
        case value |> Enum.map(&to_string/1) |> Enum.join(", ") |> String.trim() do
          "" -> nil
          joined -> joined
        end

      _ ->
        nil
    end
  end

  defp strategy_text(_meta, _key), do: nil

  defp contact_details(item) do
    %{
      address: item.address,
      city: item.city,
      state: item.state,
      zip: item.zip,
      country: item.country,
      email: item.email,
      phone: item.phone,
      website: item.website
    }
  end

  defp corporate_details(item) do
    %{
      legal_structure: item.legal_structure,
      year_established: item.year_established,
      number_of_employees: item.number_of_employees,
      profile_image_url: item.profile_image_url
    }
  end

  defp endorsement_threshold(item) do
    meta = Map.get(item, :metadata) || %{}

    value =
      Map.get(meta, "endorsement_threshold") ||
        Map.get(meta, :endorsement_threshold) ||
        Map.get(meta, "endorsement_quorum") ||
        Map.get(meta, :endorsement_quorum)

    case value do
      v when is_integer(v) and v > 0 ->
        v

      v when is_binary(v) ->
        case Integer.parse(v) do
          {parsed, _} when parsed > 0 -> parsed
          _ -> 25
        end

      _ ->
        25
    end
  end

  defp cooperative_owner?(item) do
    structure = String.downcase(to_string(item.legal_structure || ""))

    String.contains?(structure, "co-op") or String.contains?(structure, "cooperative") or
      String.contains?(structure, "collective") or String.contains?(structure, "worker-owned")
  end

  defp serialize_owner(%{user: %Ecto.Association.NotLoaded{}}), do: nil
  defp serialize_owner(%{user: nil}), do: nil

  defp serialize_owner(%{user: user}) do
    %{
      id: to_string(user.id),
      username: user.username,
      avatar_url: resolve_owner_avatar(user)
    }
  end

  defp serialize_owner(_), do: nil

  defp serialize_owner_name(%{user: %Ecto.Association.NotLoaded{}}), do: nil
  defp serialize_owner_name(%{user: nil}), do: nil
  defp serialize_owner_name(%{user: %{username: u}}) when is_binary(u), do: u
  defp serialize_owner_name(%{metadata: %{"owner_handle" => h}}) when is_binary(h), do: h
  defp serialize_owner_name(%{metadata: %{owner_handle: h}}) when is_binary(h), do: h
  defp serialize_owner_name(_), do: nil

  defp serialize_owner_avatar(%{user: %Ecto.Association.NotLoaded{}}), do: nil
  defp serialize_owner_avatar(%{user: nil}), do: nil
  defp serialize_owner_avatar(%{user: user}), do: resolve_owner_avatar(user)
  defp serialize_owner_avatar(%{metadata: %{"owner_avatar" => a}}) when is_binary(a), do: a
  defp serialize_owner_avatar(%{metadata: %{owner_avatar: a}}) when is_binary(a), do: a
  defp serialize_owner_avatar(_), do: nil

  # Resolve the avatar through the same media helper used by account payloads,
  # yielding a valid full URL (or the default) and never a broken relative path.
  defp resolve_owner_avatar(%{avatar_url: value} = user) do
    if default_avatar?(value), do: nil, else: AccountJSON.resolve_avatar(user)
  end

  defp resolve_owner_avatar(_), do: nil

  defp default_avatar?(nil), do: true
  defp default_avatar?(""), do: true
  defp default_avatar?("/default-avatar.jpg"), do: true
  defp default_avatar?(%{file_name: name}), do: default_avatar?(name)
  defp default_avatar?(%{"file_name" => name}), do: default_avatar?(name)
  defp default_avatar?(_), do: false

  defp format_datetime(%DateTime{} = dt), do: Calendar.strftime(dt, "%Y-%m-%dT%H:%M:%SZ")
  defp format_datetime(%NaiveDateTime{} = ndt), do: Calendar.strftime(ndt, "%Y-%m-%dT%H:%M:%SZ")
  defp format_datetime(_), do: nil

  defp unpack_coordinates(%Geo.Point{coordinates: {lng, lat}}),
    do: %{longitude: lng, latitude: lat}

  defp unpack_coordinates(_), do: nil
end
