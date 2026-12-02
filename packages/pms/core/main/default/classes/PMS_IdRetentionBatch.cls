/**
 * Deletes uploaded guest ID images once the ID retention period is over. Core package.
 *
 * An ID image is kept until the booking's check-out date + PMS_Settings__c.ID_Retention_Days__c (default 30). This is
 * deliberately shorter than the 36-month guest retention (PMS_GuestRetentionBatch), which only handles the guest record.
 * The due date is stored on the check-in (ID_Retention_Due__c) when the image is uploaded, and re-derived here from the
 * booking's current check-out date, so an extended stay postpones the deletion instead of losing the image early.
 *
 * For each due check-in the ContentDocument (all versions, links and shares) is deleted and ID_File_Id__c is cleared.
 * A document that is already gone counts as deleted. Any other failure leaves the field set, so the next run retries.
 * Daily from PMS_DailyJob:  Database.executeBatch(new PMS_IdRetentionBatch(), PMS_IdRetentionBatch.SCOPE_SIZE);
 *
 * without sharing: must reach every check-in. The running user must be able to delete the files (Modify All Data, or
 * owner); files uploaded through the guest site are owned by the site's guest user or the configured default owner.
 */
@NamespaceAccessible
public without sharing class PMS_IdRetentionBatch implements Database.Batchable<SObject>, Database.Stateful {
  @NamespaceAccessible
  public static final Integer SCOPE_SIZE = 50;
  @NamespaceAccessible
  public static final Integer DEFAULT_DAYS = 30;
  private static final String FALLBACK_TZ = 'Europe/Stockholm';

  private Integer deleted = 0;
  private Integer postponed = 0;
  private Integer failed = 0;
  private String firstError;

  @NamespaceAccessible
  public static Integer retentionDays() {
    Decimal d = PMS_Settings__c.getOrgDefaults().ID_Retention_Days__c;
    return d == null || d < 1 ? DEFAULT_DAYS : d.intValue();
  }

  /** Check-out date (site time zone) + retention days; null when the booking has no end. */
  @NamespaceAccessible
  public static Date dueDate(Datetime checkOut, String timeZone, Integer days) {
    if (checkOut == null) {
      return null;
    }
    return PMS_DateUtil.toLocalDate(
        checkOut,
        String.isBlank(timeZone) ? FALLBACK_TZ : timeZone
      )
      .addDays(days);
  }

  public Database.QueryLocator start(Database.BatchableContext bc) {
    Date today = Date.today();
    return Database.getQueryLocator(
      [
        SELECT
          Id,
          ID_File_Id__c,
          ID_Retention_Due__c,
          Submitted_At__c,
          Booking__r.End__c,
          Booking__r.Site__r.Time_Zone__c
        FROM PMS_Check_In__c
        WHERE
          ID_File_Id__c != NULL
          AND (ID_Retention_Due__c = NULL
          OR ID_Retention_Due__c <= :today)
      ]
    );
  }

  public void execute(
    Database.BatchableContext bc,
    List<PMS_Check_In__c> scope
  ) {
    Date today = Date.today();
    Integer days = retentionDays();
    List<PMS_Check_In__c> due = new List<PMS_Check_In__c>();
    List<PMS_Check_In__c> updates = new List<PMS_Check_In__c>();
    for (PMS_Check_In__c ci : scope) {
      Date d = dueDate(
        ci.Booking__r?.End__c,
        ci.Booking__r?.Site__r?.Time_Zone__c,
        days
      );
      if (d == null) {
        d = ci.Submitted_At__c == null
          ? today
          : ci.Submitted_At__c.date().addDays(days);
      }
      if (d > today) {
        postponed++; // stay was extended or the policy lengthened
        updates.add(new PMS_Check_In__c(Id = ci.Id, ID_Retention_Due__c = d));
      } else {
        due.add(ci);
      }
    }
    List<ContentDocument> docs = new List<ContentDocument>();
    for (PMS_Check_In__c ci : due) {
      try {
        docs.add(new ContentDocument(Id = (Id) ci.ID_File_Id__c));
      } catch (Exception e) {
        updates.add(new PMS_Check_In__c(Id = ci.Id, ID_File_Id__c = null)); // not a valid Id: nothing to delete
      }
    }
    if (!docs.isEmpty()) {
      List<Database.DeleteResult> results = Database.delete(docs, false);
      Map<Id, PMS_Check_In__c> byDoc = new Map<Id, PMS_Check_In__c>();
      for (PMS_Check_In__c ci : due) {
        byDoc.put(ci.ID_File_Id__c, ci);
      }
      for (Integer i = 0; i < results.size(); i++) {
        Database.DeleteResult r = results[i];
        PMS_Check_In__c ci = byDoc.get(docs[i].Id);
        Boolean gone = r.isSuccess();
        if (!gone) {
          for (Database.Error err : r.getErrors()) {
            gone = gone || err.getStatusCode() == StatusCode.ENTITY_IS_DELETED;
            if (!gone) {
              firstError = firstError == null ? err.getMessage() : firstError;
            }
          }
        }
        if (gone && ci != null) {
          deleted++;
          updates.add(new PMS_Check_In__c(Id = ci.Id, ID_File_Id__c = null));
        } else {
          failed++;
        }
      }
    }
    if (!updates.isEmpty()) {
      update updates;
    }
  }

  public void finish(Database.BatchableContext bc) {
    System.debug(
      LoggingLevel.INFO,
      'PMS ID retention: deleted=' +
        deleted +
        ' postponed=' +
        postponed +
        ' failed=' +
        failed +
        (firstError == null ? '' : ' firstError=' + firstError)
    );
  }
}
