# DONE FOR YOU: the region. verify-teardown.sh reads it from here, so set it only here.
# Add your own variables below (for example, the address that may SSH in).
variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}
variable "my_ip" {
  description = "Meine öffentliche IP für SSH, als /32 (z.B. 203.0.113.5/32)"
  type        = string
}