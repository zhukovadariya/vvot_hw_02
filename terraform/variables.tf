variable "cloud_id" {
  type        = string
  description = "Yandex Cloud ID"
}

variable "folder_id" {
  type        = string
  description = "Yandex Cloud Folder ID"
  default     = "b1gfmq9tiqlc23itmd9e"
}

variable "prefix" {
  type        = string
  description = "Prefix for all resources"
  default     = "lecture-summary-vvot17"
}

variable "yc_token" {
  type        = string
  description = "Yandex Cloud OAuth token"
  sensitive   = true
}