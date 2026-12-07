/**
 * Booking trigger logic:
 *  - before: default Site from Space, block double bookings (also within the same batch)
 *  - after (hotel reservations): keep Room Nights and Inventory Days in step
 */
public without sharing class PMS_BookingTriggerHandler {
  public static Boolean bypass = false;

  public static void beforeSave(
    List<PMS_Booking__c> records,
    Map<Id, PMS_Booking__c> oldMap
  ) {
    // Licence gate runs before the bypass flag so internal bypasses cannot skip it. The full suspended
    // lock (update/delete) is applied by PMS_Entitlements.guardWrites() in the trigger; this adds the
    // cap check on inserts. Inbound OTA bookings are accepted while the owner switch allows it.
    if (
      oldMap == null &&
      !PMS_Entitlements.inboundAccepted() &&
      !licenceAllowsInsert(records)
    ) {
      return;
    }
    if (bypass) {
      return;
    }
    defaultSiteFromSpace(records);
    preventOverlaps(records, oldMap);
    preventPractitionerOverlaps(records, oldMap);
  }

  public static void afterSave(
    List<PMS_Booking__c> records,
    Map<Id, PMS_Booking__c> oldMap
  ) {
    if (oldMap == null) {
      try {
        PMS_Entitlements.ensureInstallDate(); // records the pilot start; no-op once set
      } catch (Exception e) {
        System.debug(
          LoggingLevel.WARN,
          'PMS install date not recorded: ' + e.getMessage()
        );
      }
    }
    PMS_GuestStatsQueueable.onBookingSave(records, oldMap); // no-op unless real-time stats are on
    if (bypass) {
      return;
    }
    Id reservationRt = PMS_ModuleConfig.recordTypeId(
      PMS_Booking__c.SObjectType,
      'Reservation'
    );
    List<PMS_Booking__c> changed = new List<PMS_Booking__c>();
    Set<Id> typeIds = new Set<Id>();
    Date minDate;
    Date maxDate;
    for (PMS_Booking__c b : records) {
      if (b.RecordTypeId != reservationRt) {
        continue;
      }
      PMS_Booking__c old = oldMap == null ? null : oldMap.get(b.Id);
      Boolean relevant =
        old == null ||
        old.Start__c != b.Start__c ||
        old.End__c != b.End__c ||
        old.Status__c != b.Status__c ||
        old.Space__c != b.Space__c ||
        old.Room_Type_Requested__c != b.Room_Type_Requested__c ||
        old.Rate_Plan__c != b.Rate_Plan__c;
      if (!relevant) {
        continue;
      }
      changed.add(b);
      typeIds.add(b.Room_Type_Requested__c);
      for (
        PMS_Booking__c x : old == null
          ? new List<PMS_Booking__c>{ b }
          : new List<PMS_Booking__c>{ b, old }
      ) {
        typeIds.add(x.Room_Type_Requested__c);
        if (x.Start__c != null) {
          Date s = x.Start__c.date().addDays(-1);
          minDate = minDate == null || s < minDate ? s : minDate;
        }
        if (x.End__c != null) {
          Date e = x.End__c.date().addDays(1);
          maxDate = maxDate == null || e > maxDate ? e : maxDate;
        }
      }
    }
    if (changed.isEmpty()) {
      return;
    }
    PMS_BookingService.syncRoomNights(changed);
    for (PMS_Booking__c b : [
      SELECT Space__r.Space_Type__c
      FROM PMS_Booking__c
      WHERE Id IN :changed AND Space__c != NULL
    ]) {
      typeIds.add(b.Space__r.Space_Type__c);
    }
    PMS_BookingService.refreshInventory(typeIds, minDate, maxDate);
  }

  public static void beforeDelete(List<PMS_Booking__c> oldRecords) {
    PMS_GuestStatsQueueable.onBookingBeforeDelete(oldRecords); // no-op unless real-time stats are on
  }

  public static void afterDelete(List<PMS_Booking__c> oldRecords) {
    if (bypass) {
      return;
    }
    Set<Id> typeIds = new Set<Id>();
    Date minDate;
    Date maxDate;
    for (PMS_Booking__c b : oldRecords) {
      if (
        b.Room_Type_Requested__c == null ||
        b.Start__c == null ||
        b.End__c == null
      ) {
        continue;
      }
      typeIds.add(b.Room_Type_Requested__c);
      minDate = minDate == null ||
        b.Start__c.date() < minDate
        ? b.Start__c.date()
        : minDate;
      maxDate = maxDate == null ||
        b.End__c.date() > maxDate
        ? b.End__c.date().addDays(1)
        : maxDate;
    }
    PMS_BookingService.refreshInventory(typeIds, minDate, maxDate);
  }

  private static Boolean licenceAllowsInsert(List<PMS_Booking__c> records) {
    try {
      PMS_Entitlements.assertCanCreate('Booking', records.size());
      return true;
    } catch (PMS_Entitlements.LicenceException e) {
      for (PMS_Booking__c b : records) {
        b.addError(e.getMessage());
      }
      return false;
    }
  }

  private static void defaultSiteFromSpace(List<PMS_Booking__c> records) {
    Set<Id> spaceIds = new Set<Id>();
    for (PMS_Booking__c b : records) {
      if (b.Site__c == null && b.Space__c != null) {
        spaceIds.add(b.Space__c);
      }
    }
    if (spaceIds.isEmpty()) {
      return;
    }
    Map<Id, PMS_Space__c> spaces = new Map<Id, PMS_Space__c>(
      [SELECT Id, Site__c FROM PMS_Space__c WHERE Id IN :spaceIds]
    );
    for (PMS_Booking__c b : records) {
      if (b.Site__c == null && spaces.containsKey(b.Space__c)) {
        b.Site__c = spaces.get(b.Space__c).Site__c;
      }
    }
  }

  private static Boolean isBlocking(String status) {
    return !PMS_AvailabilityService.NON_BLOCKING_STATUSES.contains(status);
  }

  /**
   * True when the row must be (re)checked: new row; resource, Start or End changed; or Status went from
   * non-blocking to blocking. Moves between two blocking statuses (Confirmed to Completed) are not re-checked.
   */
  private static Boolean needsCheck(
    PMS_Booking__c b,
    PMS_Booking__c old,
    Schema.SObjectField resourceField
  ) {
    return old == null ||
      old.get(resourceField) != b.get(resourceField) ||
      old.Start__c != b.Start__c ||
      old.End__c != b.End__c ||
      (!isBlocking(old.Status__c) && isBlocking(b.Status__c));
  }

  private static void preventOverlaps(
    List<PMS_Booking__c> records,
    Map<Id, PMS_Booking__c> oldMap
  ) {
    Set<Id> batchIds = new Set<Id>();
    Set<Id> spaceIds = new Set<Id>();
    Map<Id, List<Integer>> activeBySpace = new Map<Id, List<Integer>>();
    Set<Integer> toCheck = new Set<Integer>();
    Datetime minStart;
    Datetime maxEnd;
    for (Integer i = 0; i < records.size(); i++) {
      PMS_Booking__c b = records[i];
      if (b.Id != null) {
        batchIds.add(b.Id); // every row of the save is compared in memory, never read back from the DB
      }
      if (b.Space__c == null || b.Start__c == null || b.End__c == null) {
        continue;
      }
      if (b.End__c <= b.Start__c) {
        b.End__c.addError('End must be after Start.');
        continue;
      }
      if (!isBlocking(b.Status__c)) {
        continue;
      }
      if (!activeBySpace.containsKey(b.Space__c)) {
        activeBySpace.put(b.Space__c, new List<Integer>());
      }
      activeBySpace.get(b.Space__c).add(i);
      PMS_Booking__c old = oldMap == null ? null : oldMap.get(b.Id);
      if (!needsCheck(b, old, PMS_Booking__c.Space__c)) {
        continue;
      }
      toCheck.add(i);
      spaceIds.add(b.Space__c);
      minStart = minStart == null ||
        b.Start__c < minStart
        ? b.Start__c
        : minStart;
      maxEnd = maxEnd == null || b.End__c > maxEnd ? b.End__c : maxEnd;
    }
    if (toCheck.isEmpty()) {
      return;
    }
    Map<Id, List<PMS_Booking__c>> existingBySpace = new Map<Id, List<PMS_Booking__c>>();
    for (PMS_Booking__c e : [
      SELECT Id, Name, Space__c, Start__c, End__c
      FROM PMS_Booking__c
      WHERE
        Space__c IN :spaceIds
        AND Start__c < :maxEnd
        AND End__c > :minStart
        AND Status__c NOT IN :PMS_AvailabilityService.NON_BLOCKING_STATUSES
        AND Id NOT IN :batchIds
    ]) {
      if (!existingBySpace.containsKey(e.Space__c)) {
        existingBySpace.put(e.Space__c, new List<PMS_Booking__c>());
      }
      existingBySpace.get(e.Space__c).add(e);
    }
    for (Integer i : toCheck) {
      PMS_Booking__c b = records[i];
      Boolean blocked = false;
      List<PMS_Booking__c> theirs = existingBySpace.get(b.Space__c);
      if (theirs != null) {
        for (PMS_Booking__c e : theirs) {
          if (e.Start__c < b.End__c && e.End__c > b.Start__c) {
            b.Space__c.addError(
              'Already booked by ' + e.Name + ' for an overlapping period.'
            );
            blocked = true;
            break;
          }
        }
      }
      if (blocked) {
        continue;
      }
      for (Integer j : activeBySpace.get(b.Space__c)) {
        if (j == i || (j > i && toCheck.contains(j))) {
          continue; // two checked rows are reported once, on the later one
        }
        PMS_Booking__c o = records[j];
        if (o.Start__c < b.End__c && o.End__c > b.Start__c) {
          b.Space__c.addError('Overlaps another booking in the same save.');
          break;
        }
      }
    }
  }

  /**
   * Blocks overlapping active bookings for the same practitioner (appointments). One query for the whole
   * batch, grouped by practitioner. Every row of the save is excluded from the query and compared by its NEW
   * values instead, so a bulk update that cancels A and moves B into A's old slot is allowed. The caller's
   * service layer takes the practitioner lock (PMS_AvailabilityService.lockPractitionerAndRequireFree);
   * this is the backstop for other entry points (flows, loads, the UI).
   */
  private static void preventPractitionerOverlaps(
    List<PMS_Booking__c> records,
    Map<Id, PMS_Booking__c> oldMap
  ) {
    Set<Id> batchIds = new Set<Id>();
    Set<Id> practitionerIds = new Set<Id>();
    Map<Id, List<Integer>> activeByPractitioner = new Map<Id, List<Integer>>();
    Set<Integer> toCheck = new Set<Integer>();
    Datetime minStart;
    Datetime maxEnd;
    for (Integer i = 0; i < records.size(); i++) {
      PMS_Booking__c b = records[i];
      if (b.Id != null) {
        batchIds.add(b.Id);
      }
      if (b.Practitioner__c == null || b.Start__c == null || b.End__c == null) {
        continue;
      }
      if (b.End__c <= b.Start__c) {
        continue; // reported by preventOverlaps when a Space is set; nothing to compare here
      }
      if (!isBlocking(b.Status__c)) {
        continue;
      }
      if (!activeByPractitioner.containsKey(b.Practitioner__c)) {
        activeByPractitioner.put(b.Practitioner__c, new List<Integer>());
      }
      activeByPractitioner.get(b.Practitioner__c).add(i);
      PMS_Booking__c old = oldMap == null ? null : oldMap.get(b.Id);
      if (!needsCheck(b, old, PMS_Booking__c.Practitioner__c)) {
        continue;
      }
      toCheck.add(i);
      practitionerIds.add(b.Practitioner__c);
      minStart = minStart == null ||
        b.Start__c < minStart
        ? b.Start__c
        : minStart;
      maxEnd = maxEnd == null || b.End__c > maxEnd ? b.End__c : maxEnd;
    }
    if (toCheck.isEmpty()) {
      return;
    }
    Map<Id, List<PMS_Booking__c>> existingByPractitioner = new Map<Id, List<PMS_Booking__c>>();
    for (PMS_Booking__c e : [
      SELECT Id, Name, Practitioner__c, Start__c, End__c
      FROM PMS_Booking__c
      WHERE
        Practitioner__c IN :practitionerIds
        AND Start__c < :maxEnd
        AND End__c > :minStart
        AND Status__c NOT IN :PMS_AvailabilityService.NON_BLOCKING_STATUSES
        AND Id NOT IN :batchIds
    ]) {
      if (!existingByPractitioner.containsKey(e.Practitioner__c)) {
        existingByPractitioner.put(
          e.Practitioner__c,
          new List<PMS_Booking__c>()
        );
      }
      existingByPractitioner.get(e.Practitioner__c).add(e);
    }
    for (Integer i : toCheck) {
      PMS_Booking__c b = records[i];
      Boolean blocked = false;
      List<PMS_Booking__c> theirs = existingByPractitioner.get(
        b.Practitioner__c
      );
      if (theirs != null) {
        for (PMS_Booking__c e : theirs) {
          if (e.Start__c < b.End__c && e.End__c > b.Start__c) {
            b.Practitioner__c.addError(
              'This practitioner already has booking ' +
                e.Name +
                ' during that time. Choose a different time or practitioner.'
            );
            blocked = true;
            break;
          }
        }
      }
      if (blocked) {
        continue;
      }
      for (Integer j : activeByPractitioner.get(b.Practitioner__c)) {
        if (j == i || (j > i && toCheck.contains(j))) {
          continue; // two checked rows are reported once, on the later one
        }
        PMS_Booking__c o = records[j];
        if (o.Start__c < b.End__c && o.End__c > b.Start__c) {
          b.Practitioner__c.addError(
            'This practitioner has another booking in the same save that overlaps this time. Choose a different time or practitioner.'
          );
          break;
        }
      }
    }
  }
}
