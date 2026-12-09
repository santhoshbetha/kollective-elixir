defmodule KollectiveWeb.VerificationJSON do
  @moduledoc """
  Serializes role verification applications for users and admins.
  """

  alias Kollective.Verification.RoleVerificationApplication

  def data(%RoleVerificationApplication{} = application) do
    %{
      id: to_string(application.id),
      requested_role: application.requested_role,
      status: application.status,
      credentials_data: application.credentials_data || %{},
      reference_links: application.reference_links || [],
      document_urls: application.document_urls || [],
      admin_notes: application.admin_notes,
      provider: application.provider,
      inserted_at: format_datetime(application.inserted_at),
      updated_at: format_datetime(application.updated_at),
      decided_at: format_datetime(application.decided_at),
      user: user_data(Map.get(application, :user)),
      decided_by: user_data(Map.get(application, :decided_by))
    }
  end

  def index(applications) when is_list(applications), do: Enum.map(applications, &data/1)

  defp user_data(%Ecto.Association.NotLoaded{}), do: nil
  defp user_data(nil), do: nil

  defp user_data(user) when is_map(user) do
    %{
      id: to_string(Map.get(user, :id)),
      username: Map.get(user, :username),
      display_name:
        Map.get(user, :display_name) || Map.get(user, :name) || Map.get(user, :username),
      avatar_url: Kollective.Storage.permanent_media_url(Map.get(user, :avatar_url)),
      type: to_string(Map.get(user, :type) || :citizen),
      badge_type: Map.get(user, :badge_type)
    }
  end

  defp format_datetime(%DateTime{} = value), do: Calendar.strftime(value, "%Y-%m-%dT%H:%M:%SZ")

  defp format_datetime(%NaiveDateTime{} = value),
    do: Calendar.strftime(value, "%Y-%m-%dT%H:%M:%SZ")

  defp format_datetime(_), do: nil
end
