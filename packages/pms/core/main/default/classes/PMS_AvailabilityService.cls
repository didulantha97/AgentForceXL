/**
 * Availability engine shared by all modules.
 * A space is busy when another booking on it overlaps [start, end) and is not
 * Inquiry / Cancelled / No Show.
 */
@NamespaceAccessible
public inherited sharing class PMS_AvailabilityService {
  @NamespaceAccessible
  public static final Set<String> NON_BLOCKING_STATUSES = new Set<String>{
    'Inquiry',
    'Cancelled',
    'No Show'
  };
  @NamespaceAccessible
  public static final Set<String> UNSELLABLE_SPACE_STATUSES = new Set<String>{
    'Out of Order',
    'Under Renovation'
  };

  /** Returns the ids (from the given set) that have an overlapping blocking booking. */
  @NamespaceAccessible
  public static Set<Id> busySpaceIds(
    Set<Id> spaceIds,
    Datetime startDt,
    Datetime endDt,
    Set<Id> excludeBookingIds
  ) {
    Set<Id> busy = new Set<Id>();
    if (
      spaceIds == null ||
      spaceIds.isEmpty() ||
      startDt == null ||
      endDt == null
    ) {
      return busy;
    }
    Set<Id> excluded = excludeBookingIds == null
      ? new Set<Id>()
      : excludeBookingIds;
    for (PMS_Booking__c b : [
      SELECT Id, Space__c
      FROM PMS_Booking__c
      WHERE
        Space__c IN :spaceIds
        AND Start__c < :endDt
        AND End__c > :startDt
        AND Status__c NOT IN :NON_BLOCKING_STATUSES
        AND Id NOT IN :excluded
    ]) {
      busy.add(b.Space__c);
    }
    return busy;
  }

  @NamespaceAccessible
  public static Boolean isSpaceAvailable(
    Id spaceId,
    Datetime startDt,
    Datetime endDt,
    Id excludeBookingId
  ) {
    Set<Id> excluded = excludeBookingId == null
      ? new Set<Id>()
      : new Set<Id>{ excludeBookingId };
    return !busySpaceIds(new Set<Id>{ spaceId }, startDt, endDt, excluded)
      .contains(spaceId);
  }

  /**
   * Locks the given spaces (in Id order, so concurrent transactions cannot deadlock),
   * then re-checks overlaps. Returns the subset that is still free. Callers must insert
   * the booking in the same transaction. A lock timeout becomes PMS_SlotTakenException.
   */
  @NamespaceAccessible
  public static Set<Id> lockAndCheck(
    Set<Id> spaceIds,
    Datetime startDt,
    Datetime endDt,
    Id excludeBookingId
  ) {
    Set<Id> free = new Set<Id>();
    if (spaceIds == null || spaceIds.isEmpty()) {
      return free;
    }
    try {
      // FOR UPDATE locks rows in Id order (no deadlocks); an explicit ORDER BY is not allowed with it.
      for (PMS_Space__c s : [
        SELECT Id
        FROM PMS_Space__c
        WHERE Id IN :spaceIds
        FOR UPDATE
      ]) {
        free.add(s.Id);
      }
    } catch (QueryException e) {
      // A FOR UPDATE timeout can surface as UNABLE_TO_LOCK_ROW or "Record Currently Unavailable".
      throw new PMS_SlotTakenException(
        'That space was just booked by someone else.'
      );
    }
    Set<Id> excluded = excludeBookingId == null
      ? new Set<Id>()
      : new Set<Id>{ excludeBookingId };
    free.removeAll(busySpaceIds(free, startDt, endDt, excluded));
    return free;
  }

  /**
   * Serialises appointment bookings per practitioner: locks the practitioner row, then
   * throws PMS_SlotTakenException if they already have an overlapping blocking booking.
   * Callers must insert the booking in the same transaction.
   */
  @NamespaceAccessible
  public static void lockPractitionerAndRequireFree(
    Id practitionerId,
    Datetime startDt,
    Datetime endDt,
    Id excludeBookingId
  ) {
    if (practitionerId == null || startDt == null || endDt == null) {
      return;
    }
    try {
      List<PMS_Practitioner__c> locked = [
        SELECT Id
        FROM PMS_Practitioner__c
        WHERE Id = :practitionerId
        FOR UPDATE
      ];
      if (locked.isEmpty()) {
        return;
      }
    } catch (QueryException e) {
      throw new PMS_SlotTakenException(
        'That time was just booked by someone else.'
      );
    }
    Integer clashes = [
      SELECT COUNT()
      FROM PMS_Booking__c
      WHERE
        Practitioner__c = :practitionerId
        AND Start__c < :endDt
        AND End__c > :startDt
        AND Status__c NOT IN :NON_BLOCKING_STATUSES
        AND Id != :excludeBookingId
    ];
    if (clashes > 0) {
      throw new PMS_SlotTakenException(
        'That time is already booked for this practitioner.'
      );
    }
  }

  /** Single-space form of lockAndCheck: throws PMS_SlotTakenException if the space is not free. */
  @NamespaceAccessible
  public static void lockAndRequireFree(
    Id spaceId,
    Datetime startDt,
    Datetime endDt,
    Id excludeBookingId
  ) {
    if (
      !lockAndCheck(new Set<Id>{ spaceId }, startDt, endDt, excludeBookingId)
        .contains(spaceId)
    ) {
      throw new PMS_SlotTakenException(
        'That space is already booked for those dates.'
      );
    }
  }

  /**
   * Free, sellable spaces at a site (optionally of one type) for the period,
   * able to hold the given number of occupants.
   */
  @NamespaceAccessible
  public static List<PMS_Space__c> findAvailableSpaces(
    Id siteId,
    Id spaceTypeId,
    Datetime startDt,
    Datetime endDt,
    Integer occupants
  ) {
    Integer guests = occupants == null ? 0 : occupants;
    String soql =
      'SELECT Id, Name, Site__c, Space_Type__c, Space_Type__r.Name, Floor__c, Max_Occupancy__c, ' +
      'Base_Rate__c, Operational_Status__c, RecordType.DeveloperName ' +
      'FROM PMS_Space__c WHERE Site__c = :siteId AND Bookable__c = true ' +
      'AND Operational_Status__c NOT IN :UNSELLABLE_SPACE_STATUSES';
    if (spaceTypeId != null) {
      soql += ' AND Space_Type__c = :spaceTypeId';
    }
    soql += ' ORDER BY Name LIMIT 500';
    List<PMS_Space__c> candidates = Database.query(soql);

    Map<Id, PMS_Space__c> byId = new Map<Id, PMS_Space__c>();
    for (PMS_Space__c s : candidates) {
      if (s.Max_Occupancy__c == null || s.Max_Occupancy__c >= guests) {
        byId.put(s.Id, s);
      }
    }
    Set<Id> busy = busySpaceIds(byId.keySet(), startDt, endDt, null);
    List<PMS_Space__c> free = new List<PMS_Space__c>();
    for (PMS_Space__c s : byId.values()) {
      if (!busy.contains(s.Id)) {
        free.add(s);
      }
    }
    return free;
  }

  /** Count of free rooms per space type at a site, used by the booking engine and the AI agent. */
  @NamespaceAccessible
  public static Map<Id, Integer> availableCountByType(
    Id siteId,
    Datetime startDt,
    Datetime endDt,
    Integer occupants
  ) {
    Map<Id, Integer> counts = new Map<Id, Integer>();
    for (
      PMS_Space__c s : findAvailableSpaces(
        siteId,
        null,
        startDt,
        endDt,
        occupants
      )
    ) {
      if (s.Space_Type__c == null) {
        continue;
      }
      Integer c = counts.containsKey(s.Space_Type__c)
        ? counts.get(s.Space_Type__c)
        : 0;
      counts.put(s.Space_Type__c, c + 1);
    }
    return counts;
  }
}
