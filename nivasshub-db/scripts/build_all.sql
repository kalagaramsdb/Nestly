-- Build the whole database from source. Run from the repo root in SQLCMD mode:
--   sqlcmd -S <server> -E -i scripts/build_all.sql
-- (In SSMS: Query menu > SQLCMD Mode.)
-- Order: database, security, sequences, functions, tables, views, indexes,
--        constraints (FKs need all tables), stored procedures.

:on error exit

:r database/00_create_database.sql
GO
USE [nivasshub_clone]
GO
:r database/01_security/users_and_roles.sql
GO
:r database/02_sequences/Seq_Niv_Duty_Roaster_Guard_Id.sql
GO
:r database/03_functions/FN_AdminGetStaffKYCDocument.sql
GO
:r database/03_functions/FN_Generate_OTP_Visitor_PreApproval.sql
GO
:r database/03_functions/fn_GenerateEmployeeCode.sql
GO
:r database/03_functions/fn_Get_Guard_Duty_Roster_JSON.sql
GO
:r database/03_functions/fn_Get_KYC_Dashboard_JSON.sql
GO
:r database/03_functions/fn_Get_PreApproved_Visitors_Cabs_JSON.sql
GO
:r database/03_functions/fn_Get_PreApproved_Visitors_Cabs_Web_JSON.sql
GO
:r database/03_functions/fn_Get_PreApproved_Visitors_Delivery_JSON.sql
GO
:r database/03_functions/fn_Get_PreApproved_Visitors_Delivery_JSON_Web.sql
GO
:r database/03_functions/fn_Get_PreApproved_Visitors_JSON.sql
GO
:r database/03_functions/fn_Get_PreApproved_Visitors_Web_JSON.sql
GO
:r database/03_functions/fn_Get_Scheduled_Domestic_Help_PreApprovals.sql
GO
:r database/03_functions/fn_Get_Scheduled_Domestic_Help_PreApprovals_Web.sql
GO
:r database/03_functions/Fn_Get_Society_Details.sql
GO
:r database/03_functions/fn_Get_User_KYC_Documents_Json.sql
GO
:r database/03_functions/fn_Get_Vehicle_Brands_Json.sql
GO
:r database/03_functions/fn_GetActiveSocietyNamesJSON.sql
GO
:r database/03_functions/fn_GetActiveSubscriptionPlansJson.sql
GO
:r database/03_functions/fn_GetCountriesStatesSocieties_JSON.sql
GO
:r database/03_functions/fn_GetCountryMasterJson.sql
GO
:r database/03_functions/fn_GetOwnerPetsJson.sql
GO
:r database/03_functions/fn_GetPendingVendorKYCDocuments.sql
GO
:r database/03_functions/fn_GetResidentRelations.sql
GO
:r database/03_functions/fn_GetResidentVehicles.sql
GO
:r database/03_functions/fn_GetShiftsByAdmin_JSON.sql
GO
:r database/03_functions/fn_GetSocietyGateDetails.sql
GO
:r database/03_functions/fn_GetSocietyGateDetailsJson.sql
GO
:r database/03_functions/fn_GetSocietyKYCDocuments_JSON.sql
GO
:r database/03_functions/fn_GetSocietyKYCStatus_JSON.sql
GO
:r database/03_functions/fn_GetSocietyRegistrationJson.sql
GO
:r database/03_functions/fn_GetSocietyStructure.sql
GO
:r database/03_functions/fn_GetSocietyTowerSlotData.sql
GO
:r database/03_functions/fn_GetSocietyVendorDetails.sql
GO
:r database/03_functions/fn_GetStaffDutyDetails.sql
GO
:r database/03_functions/fn_GetStaffRolesAndSocieties_Json.sql
GO
:r database/03_functions/fn_GetUserProfileJson.sql
GO
:r database/03_functions/FN_Guard_Login_Get.sql
GO
:r database/03_functions/fn_Niv_AddSocietyGet.sql
GO
:r database/03_functions/fn_NIV_Generate_Microchip.sql
GO
:r database/03_functions/fn_Niv_GetSocietyHierarchyJson.sql
GO
:r database/03_functions/FN_Society_Parking_Slots_Get.sql
GO
:r database/03_functions/fn_ValidateAdminSession.sql
GO
:r database/03_functions/fn_ValidateVendorSession.sql
GO
:r database/03_functions/fn_ValidateZipCode.sql
GO
:r database/03_functions/fn_ValidateZipCodeByCountryCode.sql
GO
:r database/03_functions/GenerateInvoiceNumber.sql
GO
:r database/03_functions/NIV_fn_Breed_By_Type.sql
GO
:r database/03_functions/UFN_GenerateOtp.sql
GO
:r database/03_functions/UFN_Get_Admin_User_KYC_Documents_JSON.sql
GO
:r database/03_functions/UFN_Get_Country_List_JSON.sql
GO
:r database/03_functions/fn_GetShiftsByAdmin.sql
GO
:r database/03_functions/FN_Society_Active_Guards_JSON.sql
GO
:r database/03_functions/fn_GetCountriesAndSocieties.sql
GO
:r database/03_functions/fn_GetCountriesAndSocieties_Web_Vendor_Login.sql
GO
:r database/03_functions/fn_Get_Visitor_Categories_Json.sql
GO
:r database/04_tables/Niv_Society_Registrations.sql
GO
:r database/04_tables/Niv_Shift_Master.sql
GO
:r database/04_tables/Niv_Vendor.sql
GO
:r database/04_tables/Niv_Staff_Details.sql
GO
:r database/04_tables/Niv_Country_List.sql
GO
:r database/04_tables/Niv_Operations_Visitor_Categories.sql
GO
:r database/04_tables/NIV_Cab_Company.sql
GO
:r database/04_tables/NIV_Food_Delivery_Companies_List.sql
GO
:r database/04_tables/NIV_Domestic_Help_Company.sql
GO
:r database/04_tables/Country_ZipPattern.sql
GO
:r database/04_tables/Niiv_Staff_Leaves.sql
GO
:r database/04_tables/Niv_Admin_Audit_Logs.sql
GO
:r database/04_tables/Niv_Admin_Sessions.sql
GO
:r database/04_tables/Niv_Admin_Users.sql
GO
:r database/04_tables/Niv_Aminities_List.sql
GO
:r database/04_tables/Niv_Apartment_Staff.sql
GO
:r database/04_tables/Niv_Apartment_Staff_Access_Logs.sql
GO
:r database/04_tables/Niv_Community_Amenities_Blackout_Dates.sql
GO
:r database/04_tables/Niv_Community_Amenities_Bookings.sql
GO
:r database/04_tables/Niv_Community_Amenities_Details.sql
GO
:r database/04_tables/Niv_Community_Amenities_Pricing.sql
GO
:r database/04_tables/Niv_Community_Amenities_Slots.sql
GO
:r database/04_tables/Niv_Community_Document_Access_Logs.sql
GO
:r database/04_tables/Niv_Community_Document_Categories.sql
GO
:r database/04_tables/Niv_Community_Documents.sql
GO
:r database/04_tables/Niv_Community_Notice_Acknowledgements.sql
GO
:r database/04_tables/Niv_Community_Notice_Categories.sql
GO
:r database/04_tables/Niv_Community_Notices.sql
GO
:r database/04_tables/Niv_Community_Poll_Options.sql
GO
:r database/04_tables/Niv_Community_Poll_Result_Summary.sql
GO
:r database/04_tables/Niv_Community_Poll_Votes.sql
GO
:r database/04_tables/Niv_Community_Polls.sql
GO
:r database/04_tables/Niv_Community_Sos_Alerts.sql
GO
:r database/04_tables/Niv_Community_Sos_Escalation_Contacts.sql
GO
:r database/04_tables/Niv_Data_Export_Logs.sql
GO
:r database/04_tables/NIV_Domestic_Staff_Role.sql
GO
:r database/04_tables/Niv_Duty_Roaster_Guard.sql
GO
:r database/04_tables/Niv_Emergency_Contact.sql
GO
:r database/04_tables/Niv_Error_Log.sql
GO
:r database/04_tables/NIV_FCM_Device_Token_Admin.sql
GO
:r database/04_tables/NIV_FCM_Device_Token_Vendor.sql
GO
:r database/04_tables/NIV_FCM_Device_Tokens.sql
GO
:r database/04_tables/Niv_Feature_Flags.sql
GO
:r database/04_tables/Niv_Finance_Advance_Payments.sql
GO
:r database/04_tables/Niv_Finance_Bank_Accounts.sql
GO
:r database/04_tables/Niv_Finance_Bank_Reconciliation.sql
GO
:r database/04_tables/Niv_Finance_Budgets.sql
GO
:r database/04_tables/Niv_Finance_Chart_Of_Accounts.sql
GO
:r database/04_tables/Niv_Finance_Expense_Categories.sql
GO
:r database/04_tables/Niv_Finance_Expenses.sql
GO
:r database/04_tables/Niv_Finance_Gst_Filings.sql
GO
:r database/04_tables/Niv_Finance_Invoice_Line_Items.sql
GO
:r database/04_tables/Niv_Finance_Invoices.sql
GO
:r database/04_tables/Niv_Finance_Journal_Voucher_Lines.sql
GO
:r database/04_tables/Niv_Finance_Journal_Vouchers.sql
GO
:r database/04_tables/Niv_Finance_Late_Fee_Rules.sql
GO
:r database/04_tables/Niv_Finance_Ledger_Entries.sql
GO
:r database/04_tables/Niv_Finance_Maintenance_Billing_Cycles.sql
GO
:r database/04_tables/Niv_Finance_Maintenance_Charge_Heads.sql
GO
:r database/04_tables/Niv_Finance_Payment_Reminders.sql
GO
:r database/04_tables/Niv_Finance_Payments.sql
GO
:r database/04_tables/Niv_Floors.sql
GO
:r database/04_tables/Niv_Gate_Details.sql
GO
:r database/04_tables/Niv_Guard_Attendance.sql
GO
:r database/04_tables/NIV_Guard_Otp_Verifications.sql
GO
:r database/04_tables/NIV_Guard_Registration_Token.sql
GO
:r database/04_tables/Niv_Integration_Configs.sql
GO
:r database/04_tables/Niv_Intelligence_Ad_Campaigns.sql
GO
:r database/04_tables/Niv_Intelligence_Ad_Impressions.sql
GO
:r database/04_tables/Niv_Intelligence_Ai_Model_Predictions.sql
GO
:r database/04_tables/Niv_Intelligence_Analytics_Snapshots.sql
GO
:r database/04_tables/Niv_Intelligence_Anomaly_Detections.sql
GO
:r database/04_tables/Niv_Intelligence_Chatbot_Conversations.sql
GO
:r database/04_tables/Niv_Intelligence_Chatbot_Intents_Master.sql
GO
:r database/04_tables/Niv_Intelligence_Dashboard_Widgets.sql
GO
:r database/04_tables/Niv_Intelligence_Onboarding_Checklist.sql
GO
:r database/04_tables/Niv_Intelligence_Referrals.sql
GO
:r database/04_tables/Niv_Intelligence_Report_Exports.sql
GO
:r database/04_tables/Niv_Intelligence_Smart_Alert_Logs.sql
GO
:r database/04_tables/Niv_Intelligence_Smart_Alert_Rule.sql
GO
:r database/04_tables/Niv_Intelligence_Society_Leads.sql
GO
:r database/04_tables/Niv_Intelligence_Usage_Metrics.sql
GO
:r database/04_tables/Niv_Intillegence_Chatbot_Messages.sql
GO
:r database/04_tables/Niv_KYC_Document_Master.sql
GO
:r database/04_tables/Niv_Operations_Access_Credential.sql
GO
:r database/04_tables/Niv_Operations_Access_Devices.sql
GO
:r database/04_tables/Niv_Operations_Access_Logs.sql
GO
:r database/04_tables/Niv_Operations_Courier_Compaine.sql
GO
:r database/04_tables/Niv_Operations_Face_Unlock_Enrollments.sql
GO
:r database/04_tables/Niv_Operations_Frequest_Visitors.sql
GO
:r database/04_tables/Niv_Operations_Intercom_Calls.sql
GO
:r database/04_tables/Niv_Operations_Package_Logs.sql
GO
:r database/04_tables/Niv_Operations_Package_Notification.sql
GO
:r database/04_tables/Niv_Operations_Parking_Allocations.sql
GO
:r database/04_tables/Niv_Operations_Parking_Slots.sql
GO
:r database/04_tables/Niv_Operations_Parking_Zones.sql
GO
:r database/04_tables/Niv_Operations_Smart_Locker.sql
GO
:r database/04_tables/Niv_Operations_SOS_Vistor_Blacklist.sql
GO
:r database/04_tables/Niv_Operations_Visitor_Entry_Logs.sql
GO
:r database/04_tables/Niv_Operations_Visitor_Parking_Logs.sql
GO
:r database/04_tables/Niv_Operations_Visitors.sql
GO
:r database/04_tables/Niv_Operations_Visitors_Pre_Approvals.sql
GO
:r database/04_tables/Niv_Operations_Visitors_Pre_Approvals_Cab.sql
GO
:r database/04_tables/Niv_Operations_Visitors_Pre_Approvals_Delivery.sql
GO
:r database/04_tables/Niv_Operations_Visitors_Pre_Approvals_Domestic_Help.sql
GO
:r database/04_tables/Niv_Otp_Verifications.sql
GO
:r database/04_tables/Niv_Password_Reset_Sessions.sql
GO
:r database/04_tables/Niv_Permissions.sql
GO
:r database/04_tables/NIV_Pet_Breeds.sql
GO
:r database/04_tables/NIV_Pet_Types.sql
GO
:r database/04_tables/NIV_Pets.sql
GO
:r database/04_tables/Niv_Proc_Error_Log.sql
GO
:r database/04_tables/Niv_Province_List.sql
GO
:r database/04_tables/NIV_Relation_Categories.sql
GO
:r database/04_tables/NIV_Relations.sql
GO
:r database/04_tables/Niv_Resident_KYC.sql
GO
:r database/04_tables/Niv_Residents.sql
GO
:r database/04_tables/Niv_Role_Permissions.sql
GO
:r database/04_tables/Niv_Roles.sql
GO
:r database/04_tables/NIV_Society_KYC_Documents.sql
GO
:r database/04_tables/Niv_Society_Registrations_Otp_Verifications.sql
GO
:r database/04_tables/Niv_Society_Settings.sql
GO
:r database/04_tables/Niv_Society_Subscriptions.sql
GO
:r database/04_tables/Niv_Society_Tokens.sql
GO
:r database/04_tables/NIV_Staff_Otp_Verifications.sql
GO
:r database/04_tables/NIV_Staff_Registration_Token.sql
GO
:r database/04_tables/NIV_Sub_Role_Categories.sql
GO
:r database/04_tables/NIV_Sub_Roles.sql
GO
:r database/04_tables/Niv_Subscription_Invoices.sql
GO
:r database/04_tables/Niv_Subscription_Plans.sql
GO
:r database/04_tables/Niv_Towers.sql
GO
:r database/04_tables/Niv_Units.sql
GO
:r database/04_tables/Niv_Units_Ownership.sql
GO
:r database/04_tables/NIV_User_KYC_Documents.sql
GO
:r database/04_tables/NIV_User_Registration_Token.sql
GO
:r database/04_tables/NIV_User_Role_Details.sql
GO
:r database/04_tables/Niv_User_Roles.sql
GO
:r database/04_tables/Niv_User_Sessions.sql
GO
:r database/04_tables/Niv_Users.sql
GO
:r database/04_tables/Niv_Vehicle_Brand_Master.sql
GO
:r database/04_tables/Niv_Vehicle_Type_Master.sql
GO
:r database/04_tables/Niv_Vehicles.sql
GO
:r database/04_tables/NIV_Vendor_KYC_Documents.sql
GO
:r database/04_tables/NIV_Vendor_MPIN_Details.sql
GO
:r database/04_tables/NIV_Vendor_Sessions.sql
GO
:r database/04_tables/Niv_Webhook_Endpoints.sql
GO
:r database/04_tables/Niv_ZipCode_Pattern.sql
GO
:r database/05_views/vw_NIV_Random.sql
GO
:r database/06_indexes/Country_ZipPattern.IX_Country_ZipPattern_CountryName.sql
GO
:r database/06_indexes/NIV_Guard_Otp_Verifications.IX_otp_lookup.sql
GO
:r database/06_indexes/Niv_Operations_Visitors_Pre_Approvals_Cab.IX_Niv_Ops_Visitors_Pre_Appr_Cab_vehicle_number.sql
GO
:r database/06_indexes/Niv_Operations_Visitors_Pre_Approvals_Delivery.IX_Niv_Ops_Visitors_Pre_Appr_Delivery_resident_id.sql
GO
:r database/06_indexes/Niv_Password_Reset_Sessions.IX_Niv_Password_Reset_Sessions_UserId.sql
GO
:r database/06_indexes/Niv_Password_Reset_Sessions.UX_Niv_Password_Reset_Sessions_Token.sql
GO
:r database/06_indexes/NIV_Pets.IX_NIV_Pets_owner.sql
GO
:r database/06_indexes/NIV_Pets.UX_NIV_Pets_microchip.sql
GO
:r database/06_indexes/Niv_Society_Tokens.idx_niv_society_tokens_society_id.sql
GO
:r database/06_indexes/Niv_Society_Tokens.idx_niv_society_tokens_status.sql
GO
:r database/06_indexes/Niv_Society_Tokens.IX_Niv_Society_Tokens_1.sql
GO
:r database/06_indexes/NIV_Staff_Otp_Verifications.IX_NIV_Staff_Otp_Verifications_lookup.sql
GO
:r database/06_indexes/NIV_User_KYC_Documents.IX_KYC_documents_soc_id.sql
GO
:r database/06_indexes/NIV_User_KYC_Documents.IX_KYC_documents_status.sql
GO
:r database/06_indexes/NIV_User_KYC_Documents.IX_KYC_documents_user_id.sql
GO
:r database/06_indexes/Niv_User_Sessions.IX_Niv_User_Sessions.sql
GO
:r database/06_indexes/Niv_User_Sessions.IX_Niv_User_Sessions_1.sql
GO
:r database/06_indexes/Niv_User_Sessions.IX_Niv_User_Sessions_2.sql
GO
:r database/06_indexes/Niv_Vehicle_Brand_Master.IX_Niv_Vehicle_Brand_Master_Active.sql
GO
:r database/06_indexes/NIV_Vendor_Sessions.IX_NIV_Vendor_Sessions.sql
GO
:r database/06_indexes/Niv_ZipCode_Pattern.IX_Niv_ZipCode_Pattern_CountryCode.sql
GO
:r database/07_constraints/Niiv_Staff_Leaves.sql
GO
:r database/07_constraints/Niv_Admin_Audit_Logs.sql
GO
:r database/07_constraints/Niv_Admin_Sessions.sql
GO
:r database/07_constraints/Niv_Admin_Users.sql
GO
:r database/07_constraints/Niv_Aminities_List.sql
GO
:r database/07_constraints/Niv_Apartment_Staff.sql
GO
:r database/07_constraints/Niv_Apartment_Staff_Access_Logs.sql
GO
:r database/07_constraints/NIV_Cab_Company.sql
GO
:r database/07_constraints/Niv_Community_Amenities_Blackout_Dates.sql
GO
:r database/07_constraints/Niv_Community_Amenities_Bookings.sql
GO
:r database/07_constraints/Niv_Community_Amenities_Details.sql
GO
:r database/07_constraints/Niv_Community_Amenities_Slots.sql
GO
:r database/07_constraints/Niv_Community_Document_Access_Logs.sql
GO
:r database/07_constraints/Niv_Community_Documents.sql
GO
:r database/07_constraints/Niv_Community_Notice_Acknowledgements.sql
GO
:r database/07_constraints/Niv_Community_Notices.sql
GO
:r database/07_constraints/Niv_Community_Poll_Options.sql
GO
:r database/07_constraints/Niv_Community_Poll_Result_Summary.sql
GO
:r database/07_constraints/Niv_Community_Poll_Votes.sql
GO
:r database/07_constraints/Niv_Community_Polls.sql
GO
:r database/07_constraints/Niv_Community_Sos_Alerts.sql
GO
:r database/07_constraints/Niv_Community_Sos_Escalation_Contacts.sql
GO
:r database/07_constraints/Niv_Data_Export_Logs.sql
GO
:r database/07_constraints/NIV_Domestic_Help_Company.sql
GO
:r database/07_constraints/NIV_Domestic_Staff_Role.sql
GO
:r database/07_constraints/Niv_Duty_Roaster_Guard.sql
GO
:r database/07_constraints/Niv_Emergency_Contact.sql
GO
:r database/07_constraints/Niv_Error_Log.sql
GO
:r database/07_constraints/NIV_FCM_Device_Token_Admin.sql
GO
:r database/07_constraints/NIV_FCM_Device_Token_Vendor.sql
GO
:r database/07_constraints/NIV_FCM_Device_Tokens.sql
GO
:r database/07_constraints/Niv_Feature_Flags.sql
GO
:r database/07_constraints/Niv_Finance_Advance_Payments.sql
GO
:r database/07_constraints/Niv_Finance_Bank_Accounts.sql
GO
:r database/07_constraints/Niv_Finance_Bank_Reconciliation.sql
GO
:r database/07_constraints/Niv_Finance_Budgets.sql
GO
:r database/07_constraints/Niv_Finance_Chart_Of_Accounts.sql
GO
:r database/07_constraints/Niv_Finance_Expense_Categories.sql
GO
:r database/07_constraints/Niv_Finance_Expenses.sql
GO
:r database/07_constraints/Niv_Finance_Gst_Filings.sql
GO
:r database/07_constraints/Niv_Finance_Invoice_Line_Items.sql
GO
:r database/07_constraints/Niv_Finance_Invoices.sql
GO
:r database/07_constraints/Niv_Finance_Journal_Voucher_Lines.sql
GO
:r database/07_constraints/Niv_Finance_Journal_Vouchers.sql
GO
:r database/07_constraints/Niv_Finance_Late_Fee_Rules.sql
GO
:r database/07_constraints/Niv_Finance_Ledger_Entries.sql
GO
:r database/07_constraints/Niv_Finance_Maintenance_Billing_Cycles.sql
GO
:r database/07_constraints/Niv_Finance_Maintenance_Charge_Heads.sql
GO
:r database/07_constraints/Niv_Finance_Payment_Reminders.sql
GO
:r database/07_constraints/Niv_Finance_Payments.sql
GO
:r database/07_constraints/Niv_Floors.sql
GO
:r database/07_constraints/NIV_Food_Delivery_Companies_List.sql
GO
:r database/07_constraints/Niv_Gate_Details.sql
GO
:r database/07_constraints/Niv_Guard_Attendance.sql
GO
:r database/07_constraints/NIV_Guard_Otp_Verifications.sql
GO
:r database/07_constraints/NIV_Guard_Registration_Token.sql
GO
:r database/07_constraints/Niv_Integration_Configs.sql
GO
:r database/07_constraints/Niv_Intelligence_Ad_Impressions.sql
GO
:r database/07_constraints/Niv_Intelligence_Ai_Model_Predictions.sql
GO
:r database/07_constraints/Niv_Intelligence_Analytics_Snapshots.sql
GO
:r database/07_constraints/Niv_Intelligence_Anomaly_Detections.sql
GO
:r database/07_constraints/Niv_Intelligence_Chatbot_Conversations.sql
GO
:r database/07_constraints/Niv_Intelligence_Onboarding_Checklist.sql
GO
:r database/07_constraints/Niv_Intelligence_Referrals.sql
GO
:r database/07_constraints/Niv_Intelligence_Smart_Alert_Logs.sql
GO
:r database/07_constraints/Niv_Intelligence_Smart_Alert_Rule.sql
GO
:r database/07_constraints/Niv_Intelligence_Usage_Metrics.sql
GO
:r database/07_constraints/Niv_Intillegence_Chatbot_Messages.sql
GO
:r database/07_constraints/Niv_KYC_Document_Master.sql
GO
:r database/07_constraints/Niv_Operations_Access_Credential.sql
GO
:r database/07_constraints/Niv_Operations_Access_Devices.sql
GO
:r database/07_constraints/Niv_Operations_Access_Logs.sql
GO
:r database/07_constraints/Niv_Operations_Face_Unlock_Enrollments.sql
GO
:r database/07_constraints/Niv_Operations_Frequest_Visitors.sql
GO
:r database/07_constraints/Niv_Operations_Intercom_Calls.sql
GO
:r database/07_constraints/Niv_Operations_Package_Logs.sql
GO
:r database/07_constraints/Niv_Operations_Package_Notification.sql
GO
:r database/07_constraints/Niv_Operations_Parking_Allocations.sql
GO
:r database/07_constraints/Niv_Operations_Parking_Slots.sql
GO
:r database/07_constraints/Niv_Operations_Parking_Zones.sql
GO
:r database/07_constraints/Niv_Operations_Smart_Locker.sql
GO
:r database/07_constraints/Niv_Operations_SOS_Vistor_Blacklist.sql
GO
:r database/07_constraints/Niv_Operations_Visitor_Entry_Logs.sql
GO
:r database/07_constraints/Niv_Operations_Visitor_Parking_Logs.sql
GO
:r database/07_constraints/Niv_Operations_Visitors.sql
GO
:r database/07_constraints/Niv_Operations_Visitors_Pre_Approvals.sql
GO
:r database/07_constraints/Niv_Operations_Visitors_Pre_Approvals_Cab.sql
GO
:r database/07_constraints/Niv_Operations_Visitors_Pre_Approvals_Delivery.sql
GO
:r database/07_constraints/Niv_Operations_Visitors_Pre_Approvals_Domestic_Help.sql
GO
:r database/07_constraints/Niv_Otp_Verifications.sql
GO
:r database/07_constraints/Niv_Password_Reset_Sessions.sql
GO
:r database/07_constraints/NIV_Pet_Breeds.sql
GO
:r database/07_constraints/NIV_Pet_Types.sql
GO
:r database/07_constraints/NIV_Pets.sql
GO
:r database/07_constraints/Niv_Proc_Error_Log.sql
GO
:r database/07_constraints/Niv_Province_List.sql
GO
:r database/07_constraints/NIV_Relation_Categories.sql
GO
:r database/07_constraints/NIV_Relations.sql
GO
:r database/07_constraints/Niv_Resident_KYC.sql
GO
:r database/07_constraints/Niv_Residents.sql
GO
:r database/07_constraints/Niv_Role_Permissions.sql
GO
:r database/07_constraints/Niv_Shift_Master.sql
GO
:r database/07_constraints/NIV_Society_KYC_Documents.sql
GO
:r database/07_constraints/Niv_Society_Registrations.sql
GO
:r database/07_constraints/Niv_Society_Registrations_Otp_Verifications.sql
GO
:r database/07_constraints/Niv_Society_Settings.sql
GO
:r database/07_constraints/Niv_Society_Subscriptions.sql
GO
:r database/07_constraints/Niv_Society_Tokens.sql
GO
:r database/07_constraints/Niv_Staff_Details.sql
GO
:r database/07_constraints/NIV_Staff_Otp_Verifications.sql
GO
:r database/07_constraints/NIV_Staff_Registration_Token.sql
GO
:r database/07_constraints/NIV_Sub_Role_Categories.sql
GO
:r database/07_constraints/NIV_Sub_Roles.sql
GO
:r database/07_constraints/Niv_Subscription_Invoices.sql
GO
:r database/07_constraints/Niv_Towers.sql
GO
:r database/07_constraints/Niv_Units.sql
GO
:r database/07_constraints/Niv_Units_Ownership.sql
GO
:r database/07_constraints/NIV_User_KYC_Documents.sql
GO
:r database/07_constraints/NIV_User_Registration_Token.sql
GO
:r database/07_constraints/NIV_User_Role_Details.sql
GO
:r database/07_constraints/Niv_User_Roles.sql
GO
:r database/07_constraints/Niv_User_Sessions.sql
GO
:r database/07_constraints/Niv_Users.sql
GO
:r database/07_constraints/Niv_Vehicle_Brand_Master.sql
GO
:r database/07_constraints/Niv_Vehicle_Type_Master.sql
GO
:r database/07_constraints/Niv_Vehicles.sql
GO
:r database/07_constraints/Niv_Vendor.sql
GO
:r database/07_constraints/NIV_Vendor_KYC_Documents.sql
GO
:r database/07_constraints/NIV_Vendor_MPIN_Details.sql
GO
:r database/07_constraints/NIV_Vendor_Sessions.sql
GO
:r database/07_constraints/Niv_Webhook_Endpoints.sql
GO
:r database/08_stored_procedures/Niv_Add_Society_Units.sql
GO
:r database/08_stored_procedures/NIV_Admin_Get_Society_Gate_Details.sql
GO
:r database/08_stored_procedures/NIV_Guard_Registration_OTP_Verification.sql
GO
:r database/08_stored_procedures/USP_Add_Family_GET.sql
GO
:r database/08_stored_procedures/USP_Add_Pet_GET.sql
GO
:r database/08_stored_procedures/USP_Add_Society_Get.sql
GO
:r database/08_stored_procedures/USP_Add_Society_Get_Countries_States_Societies.sql
GO
:r database/08_stored_procedures/USP_Add_Society_Towers.sql
GO
:r database/08_stored_procedures/USP_Admin_Add_Gate.sql
GO
:r database/08_stored_procedures/USP_Admin_Add_Parking_Slot_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Add_Parking_Slots.sql
GO
:r database/08_stored_procedures/USP_Admin_Create_Shift.sql
GO
:r database/08_stored_procedures/USP_Admin_Deactivate_Society.sql
GO
:r database/08_stored_procedures/USP_Admin_Deactivate_Society_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Domestic_Staff_Registration_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Edit_Delete_Gate.sql
GO
:r database/08_stored_procedures/USP_Admin_Forget_Password_Umail_Check.sql
GO
:r database/08_stored_procedures/USP_Admin_Get_Guard_Duty.sql
GO
:r database/08_stored_procedures/USP_Admin_Get_Guard_Duty_Details.sql
GO
:r database/08_stored_procedures/USP_Admin_Get_Subscription_Plans_Countries_States.sql
GO
:r database/08_stored_procedures/USP_Admin_Guard_Duty_Roster.sql
GO
:r database/08_stored_procedures/USP_Admin_Guard_KYC_Documents_GET.sql
GO
:r database/08_stored_procedures/USP_Admin_KYC_Details_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_KYS_Details_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Login.sql
GO
:r database/08_stored_procedures/USP_Admin_Logout.sql
GO
:r database/08_stored_procedures/USP_Admin_Make_Guard_Security_Admin.sql
GO
:r database/08_stored_procedures/USP_Admin_Make_Guard_Security_Admin_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Profile_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Profile_Update.sql
GO
:r database/08_stored_procedures/USP_Admin_Reactivate_Society.sql
GO
:r database/08_stored_procedures/USP_Admin_Register_Domestic_Staff.sql
GO
:r database/08_stored_procedures/USP_Admin_Register_Guard.sql
GO
:r database/08_stored_procedures/USP_Admin_Register_Guard_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Reset_Password.sql
GO
:r database/08_stored_procedures/USP_Admin_Societ_KYC_Approve_Reject.sql
GO
:r database/08_stored_procedures/USP_Admin_Society_Gate_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Society_Registration.sql
GO
:r database/08_stored_procedures/USP_Admin_Society_Registration_User_Mobile_Mail.sql
GO
:r database/08_stored_procedures/USP_Admin_Society_Registration_Verify_OTP.sql
GO
:r database/08_stored_procedures/USP_Admin_Society_Shift_Get.sql
GO
:r database/08_stored_procedures/USP_Admin_Staff_KYC_Approve_Reject.sql
GO
:r database/08_stored_procedures/USP_Admin_Staff_KYC_Documents_GET.sql
GO
:r database/08_stored_procedures/USP_Admin_Staff_Registration_Verify_OTP.sql
GO
:r database/08_stored_procedures/USP_Admin_Verify_OTP.sql
GO
:r database/08_stored_procedures/USP_Allocate_Parking_Slot.sql
GO
:r database/08_stored_procedures/USP_Forgot_Password_Verify_OTP.sql
GO
:r database/08_stored_procedures/USP_FP_Update_Password.sql
GO
:r database/08_stored_procedures/usp_generate_otp_guard.sql
GO
:r database/08_stored_procedures/USP_Get_Active_Vendor_Staff_Details.sql
GO
:r database/08_stored_procedures/USP_Get_Admin_Society_KYC_Dashboard_JSON.sql
GO
:r database/08_stored_procedures/USP_Get_Admin_User_KYC_Documents_JSON.sql
GO
:r database/08_stored_procedures/USP_Get_Scheduled_Domestic_Help_PreApprovals.sql
GO
:r database/08_stored_procedures/USP_Get_Scheduled_Domestic_Help_PreApprovals_Web.sql
GO
:r database/08_stored_procedures/usp_Get_Society_Vendor_Staff.sql
GO
:r database/08_stored_procedures/USP_Get_User_Country_List.sql
GO
:r database/08_stored_procedures/USP_Get_User_KYC_Documents_Json.sql
GO
:r database/08_stored_procedures/USP_Get_Vehicle_Brands_Json.sql
GO
:r database/08_stored_procedures/USP_Get_Verification_Society_Mobile_Mail.sql
GO
:r database/08_stored_procedures/usp_GetActiveSocietyNamesJSON.sql
GO
:r database/08_stored_procedures/usp_GetResidentVehicles.sql
GO
:r database/08_stored_procedures/USP_GetVisitorsByCategory.sql
GO
:r database/08_stored_procedures/USP_Guard_Clockin.sql
GO
:r database/08_stored_procedures/USP_Guard_Clockin_Web.sql
GO
:r database/08_stored_procedures/USP_Guard_Clockout.sql
GO
:r database/08_stored_procedures/USP_Guard_Clockout_Web.sql
GO
:r database/08_stored_procedures/USP_Guard_Guest_Arrived_Atgate.sql
GO
:r database/08_stored_procedures/USP_Guard_Guest_Arrived_Atgate_Web.sql
GO
:r database/08_stored_procedures/USP_Guard_KYC_Documents_Approve_Reject.sql
GO
:r database/08_stored_procedures/USP_Guard_Login_Get.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Cab_Arrived_Atgate.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Cab_Arrived_Atgate_Web.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Delivery_Arrived_Atgate.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Delivery_Arrived_Atgate_Web.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Domestic_Help_Arrived_Atgate.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Domestic_Help_Arrived_Atgate_Web.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Get_Cab_Details.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Get_Cab_Details_Web.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Get_Delivery_Details.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Get_Delivery_Details_Web.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Get_Guest_Details.sql
GO
:r database/08_stored_procedures/USP_Guard_Preapproved_Get_Guest_Details_Web.sql
GO
:r database/08_stored_procedures/usp_NIV_GetRelationsByCategory.sql
GO
:r database/08_stored_procedures/USP_Registration_Get_Society_Details.sql
GO
:r database/08_stored_procedures/usp_ResendOTP.sql
GO
:r database/08_stored_procedures/USP_Society_Active_Guards_Get.sql
GO
:r database/08_stored_procedures/USP_Society_KYC_Reupload.sql
GO
:r database/08_stored_procedures/USP_Society_KYC_Upload.sql
GO
:r database/08_stored_procedures/USP_Society_Mobile_Verification.sql
GO
:r database/08_stored_procedures/USP_Society_Parking_Slots_Get.sql
GO
:r database/08_stored_procedures/USP_Society_User_Verify_OTP.sql
GO
:r database/08_stored_procedures/USP_Society_Verification_Login.sql
GO
:r database/08_stored_procedures/usp_staff_generate_otp_guard.sql
GO
:r database/08_stored_procedures/USP_User_Add_Family.sql
GO
:r database/08_stored_procedures/USP_User_Add_Pet.sql
GO
:r database/08_stored_procedures/USP_User_Add_Society.sql
GO
:r database/08_stored_procedures/USP_User_Add_Vehicle.sql
GO
:r database/08_stored_procedures/USP_User_Forgot_Password.sql
GO
:r database/08_stored_procedures/USP_User_Get_Profile.sql
GO
:r database/08_stored_procedures/USP_User_KYC_Approve_Reject.sql
GO
:r database/08_stored_procedures/USP_User_KYC_Document_Re_Upload.sql
GO
:r database/08_stored_procedures/USP_User_KYC_Upload.sql
GO
:r database/08_stored_procedures/USP_User_login.sql
GO
:r database/08_stored_procedures/USP_User_Own_Get_Properities.sql
GO
:r database/08_stored_procedures/USP_User_Pre_Approval.sql
GO
:r database/08_stored_procedures/USP_User_Pre_Approval_Cab.sql
GO
:r database/08_stored_procedures/USP_User_Pre_Approval_Delivery.sql
GO
:r database/08_stored_procedures/USP_User_Pre_Approval_Domestic_Help.sql
GO
:r database/08_stored_procedures/USP_User_Registration.sql
GO
:r database/08_stored_procedures/USP_User_Registration_Get.sql
GO
:r database/08_stored_procedures/USP_User_Registration_KYC_GET.sql
GO
:r database/08_stored_procedures/USP_User_Registration_Mobile_Mail_Check.sql
GO
:r database/08_stored_procedures/USP_Vendor_Generate_MPIN.sql
GO
:r database/08_stored_procedures/USP_Vendor_Generate_MPIN_Web.sql
GO
:r database/08_stored_procedures/USP_Vendor_Get_Guard_Duty_Details.sql
GO
:r database/08_stored_procedures/USP_Vendor_Login.sql
GO
:r database/08_stored_procedures/USP_Vendor_Login_Verification.sql
GO
:r database/08_stored_procedures/USP_Vendor_Login_Web.sql
GO
:r database/08_stored_procedures/USP_Vendor_Login_Web_Get.sql
GO
:r database/08_stored_procedures/USP_Vendor_Login_Web_Verification.sql
GO
:r database/08_stored_procedures/USP_Vendor_Verify_mpin.sql
GO
:r database/08_stored_procedures/USP_Vendor_Verify_MPIN_With_Mobile_Number.sql
GO
:r database/08_stored_procedures/usp_verify_otp_guard.sql
GO
:r database/08_stored_procedures/usp_verify_otp_staff.sql
GO
:r database/08_stored_procedures/USP_Verify_User_Registration_OTP.sql
GO
