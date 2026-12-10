defmodule KollectiveWeb.UserJSON do
  @moduledoc """
  Unified Account Identity Profile Serializer.
  Formats structural user database metadata matrices safely for the React UI.
  """

  def show(%{user: user}) do
    %{data: data(user)}
  end

  def data(user) do
    # 🚀 PERMANENT MEDIA RESOLUTION: Always rebuild public URLs from the stored
    # object key/URL and strip any short-lived S3 signature parameters.
    avatar = KollectiveWeb.AccountJSON.resolve_avatar(user) || "/default-avatar.jpg"
    cover = KollectiveWeb.AccountJSON.resolve_cover(user) || "/default-banner-bg.jpg"

    %{
      id: user.id,
      username: user.username,
      display_name: user.display_name || user.username,
      bio: user.bio || "",
      email: user.email,
      dm_privacy: user.dm_privacy || "everyone",
      can_message: false,

      # 📸 HIGH-PERFORMANCE VISUAL ASSET FIELDS
      avatar_url: avatar,
      avatar: avatar,
      cover_image_url: cover,
      cover_image: cover,
      cover: cover,
      header: cover,
      header_url: cover,
      banner: cover,

      # POLITICAL IDS (For API Calls)
      districts: %{
        l1: user.district_l1_id,
        l2: user.district_l2_id,
        l3: user.district_l3_id
      },

      # READABLE NAMES (For UI Labels/Breadcrumbs)
      district_names: %{
        l1:
          (Ecto.assoc_loaded?(user.district_l1) && user.district_l1 && user.district_l1.name) ||
            "National",
        l2:
          (Ecto.assoc_loaded?(user.district_l2) && user.district_l2 && user.district_l2.name) ||
            "State",
        l3:
          (Ecto.assoc_loaded?(user.district_l3) && user.district_l3 && user.district_l3.name) ||
            "Local"
      },

      # GEOGRAPHY
      city_name: user.city_name || (Ecto.assoc_loaded?(user.city) && user.city && user.city.name),
      state: user.state,
      state_updated_at: user.state_updated_at,
      state_locked: Kollective.Accounts.User.state_locked?(user),
      state_unlock_at:
        case Kollective.Accounts.User.state_unlock_at(user) do
          %DateTime{} = dt -> DateTime.to_iso8601(dt)
          _ -> nil
        end,
      country: user.country,
      country_code: user.country,
      street_address: user.street_address,
      county: user.county,
      school_district_code: user.school_district_code,
      city_council_district_code: user.city_council_district_code,
      is_candidate: user.is_candidate,
      is_verified_candidate: user.is_verified_candidate,
      settings: %{
        auto_play_gifs: user.auto_play_gifs
      },
      memberships: KollectiveWeb.AccountJSON.serialize_memberships(user.id)
    }
  end
end
