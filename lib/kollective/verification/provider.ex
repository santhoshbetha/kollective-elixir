defmodule Kollective.Verification.Provider do
  @moduledoc """
  Pluggable verification adapter boundary.

  The default `Kollective.Verification.AdminReviewProvider` leaves applications
  pending for a human admin. Future adapters (ORCID, Press API, third-party KYC)
  can implement this behaviour and be selected via `config :kollective,
  :verification_provider, MyProvider` without changing controller routes or the
  frontend contract.
  """

  alias Kollective.Verification.RoleVerificationApplication

  @callback name() :: String.t()

  @doc """
  Called after the application row is persisted. The provider may leave it
  pending, enrich it, or auto-approve it by returning an updated application.
  """
  @callback submit(RoleVerificationApplication.t(), map()) ::
              {:ok, RoleVerificationApplication.t()} | {:error, term()}
end
