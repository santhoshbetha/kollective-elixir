defmodule Kollective.Verification.AdminReviewProvider do
  @moduledoc """
  Default verification provider: every role application stays `pending` until an
  administrator reviews the submitted credentials, links, and documents.
  """
  @behaviour Kollective.Verification.Provider

  alias Kollective.Verification.RoleVerificationApplication

  @impl true
  def name, do: "admin_review"

  @impl true
  def submit(%RoleVerificationApplication{} = application, _attrs) do
    {:ok, application}
  end
end
