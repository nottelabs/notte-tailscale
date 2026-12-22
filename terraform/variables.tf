variable "session_tag" {
  description = "Tag carried by Notte browser sessions. Must match the tag on the OAuth client you connect in the Notte console."
  type        = string
  default     = "tag:notte"

  validation {
    condition     = startswith(var.session_tag, "tag:")
    error_message = "session_tag must start with \"tag:\"."
  }
}

variable "exit_tag" {
  description = "Tag for devices that Notte sessions may use as exit nodes."
  type        = string
  default     = "tag:notte-exit"

  validation {
    condition     = startswith(var.exit_tag, "tag:")
    error_message = "exit_tag must start with \"tag:\"."
  }
}

variable "tag_owners" {
  description = "Who may apply both tags. Defaults to tailnet admins."
  type        = list(string)
  default     = ["autogroup:admin"]
}

variable "manage_policy" {
  description = "Write the tailnet policy file. The written policy is base_policy plus the Notte sections, and it replaces the whole policy in your tailnet."
  type        = bool
  default     = false
}

variable "base_policy" {
  description = "Your existing tailnet policy as plain JSON (no comments or trailing commas). Used only when manage_policy is true. The Notte sections are merged into it."
  type        = string
  default     = "{}"

  validation {
    condition     = can(keys(jsondecode(var.base_policy)))
    error_message = "base_policy must be a plain JSON object. Convert a HuJSON policy with `hujsonfmt -s`."
  }
}

variable "overwrite_existing_policy" {
  description = "Let Terraform replace a policy it has not imported. Leave false and import the policy first unless you are sure base_policy holds everything you need."
  type        = bool
  default     = false
}

variable "create_exit_auth_key" {
  description = "Create an auth key that enrolls devices with exit_tag."
  type        = bool
  default     = true
}

variable "exit_auth_key_reusable" {
  description = "Let the exit auth key enroll more than one device. Use false to hand each end user their own single-use key."
  type        = bool
  default     = true
}

variable "exit_auth_key_expiry_seconds" {
  description = "Lifetime of the exit auth key, in seconds. Devices that already joined stay enrolled after the key expires. Tailscale allows at most 90 days."
  type        = number
  default     = 7776000
}

variable "list_exit_devices" {
  description = "Read the tailnet's devices and output the stable node ID of each exit_tag device. Needs the devices:core:read scope."
  type        = bool
  default     = true
}

variable "create_session_oauth_client" {
  description = "Create the OAuth client Notte sessions join with (scope auth_keys, tag session_tag). Connect its ID and secret in the Notte console. Needs a Terraform credential that may create OAuth clients."
  type        = bool
  default     = false
}

variable "create_enrollment_oauth_client" {
  description = "Create an OAuth client for enrolling end-user devices (scopes auth_keys, devices:core:read, devices:posture_attributes, tag exit_tag). Needs a Terraform credential that may create OAuth clients."
  type        = bool
  default     = false
}

variable "isolation_test_members" {
  description = "Tailnet members (emails) to add policy tests for: each member cannot reach exit devices, and neither exit devices nor sessions can reach the member's devices."
  type        = list(string)
  default     = []
}
