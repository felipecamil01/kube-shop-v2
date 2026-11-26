variable "project_id" {
  description = "Google Cloud project ID."
  type        = string
}

variable "region" {
  description = "Google Cloud region. Use a US region eligible for the e2-micro Free Tier."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "Google Cloud zone in the selected region."
  type        = string
  default     = "us-central1-a"
}

variable "environment" {
  description = "Environment label for the provisioned resources."
  type        = string
  default     = "demo"

  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,15}$", var.environment))
    error_message = "environment must start with a lowercase letter and contain only lowercase letters, digits, or hyphens (maximum 16 characters)."
  }
}

variable "app_vm_name" {
  description = "Name of the application VM."
  type        = string
  default     = "kubeshop-app"

  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]*[a-z0-9])?$", var.app_vm_name)) && length(var.app_vm_name) <= 63
    error_message = "app_vm_name must be a valid Google Compute Engine instance name."
  }
}

variable "db_vm_name" {
  description = "Name of the MongoDB VM."
  type        = string
  default     = "kubeshop-db"

  validation {
    condition     = can(regex("^[a-z]([-a-z0-9]*[a-z0-9])?$", var.db_vm_name)) && length(var.db_vm_name) <= 63
    error_message = "db_vm_name must be a valid Google Compute Engine instance name."
  }
}

variable "machine_type" {
  description = "Machine type used for both VMs. e2-micro is the lowest-cost option."
  type        = string
  default     = "e2-micro"

  validation {
    condition     = contains(["e2-micro", "e2-small", "e2-medium"], var.machine_type)
    error_message = "machine_type must be e2-micro, e2-small, or e2-medium."
  }
}

variable "app_disk_size_gb" {
  description = "Application VM boot disk size in GB."
  type        = number
  default     = 10

  validation {
    condition     = var.app_disk_size_gb >= 10 && var.app_disk_size_gb <= 100
    error_message = "app_disk_size_gb must be between 10 and 100."
  }
}

variable "db_disk_size_gb" {
  description = "MongoDB VM boot disk size in GB."
  type        = number
  default     = 10

  validation {
    condition     = var.db_disk_size_gb >= 10 && var.db_disk_size_gb <= 100
    error_message = "db_disk_size_gb must be between 10 and 100."
  }
}

variable "db_data_disk_size_gb" {
  description = "Separate persistent data disk size for MongoDB, in GB."
  type        = number
  default     = 10

  validation {
    condition     = var.db_data_disk_size_gb >= 10 && var.db_data_disk_size_gb <= 500
    error_message = "db_data_disk_size_gb must be between 10 and 500."
  }
}
