/**
 * Portal "My data" (pmsMyData): the signed-in user's own Contact data, a capped summary of their bookings
 * and invoices for export, and an erasure request. Portal users only. Runs without sharing and pins every
 * query to the user's own Contact (ContactId on the User record), never to a caller-supplied id.
 *
 * requestErasure only creates a PMS_Erasure_Request__c (one open request per contact); nothing is deleted
 * until staff approve it (PMS_ErasureRequestService).
 */
public without sharing class PMS_PortalPrivacyController {
  public static final Integer ROW_LIMIT = 100;
  private static final Set<String> OPEN = new Set<String>{
    'Requested',
    'Approved'
  };

  @TestVisible
  private static Id testContactId;

  public class MyData {
    @AuraEnabled
    public Map<String, Object> contact = new Map<String, Object>();
    @AuraEnabled
    public List<Map<String, Object>> bookings = new List<Map<String, Object>>();
    @AuraEnabled
    public List<Map<String, Object>> invoices = new List<Map<String, Object>>();
    @AuraEnabled
    public Boolean truncated = false;
    @AuraEnabled
    public Boolean anonymised = false;
    @AuraEnabled
    public RequestInfo openRequest;
    @AuraEnabled
    public Datetime exportedAt;
  }

  public class RequestInfo {
    @AuraEnabled
    public Id id;
    @AuraEnabled
    public String status;
    @AuraEnabled
    public Datetime requestedAt;
  }

  @AuraEnabled
  public static MyData getMyData() {
    try {
      Id contactId = myContactId();
      MyData out = new MyData();
      out.exportedAt = Datetime.now();
      Contact c = [
        SELECT
          Id,
          FirstName,
          LastName,
          Email,
          Phone,
          MobilePhone,
          MailingStreet,
          MailingPostalCode,
          MailingCity,
          MailingCountry,
          PMS_Anonymised__c
        FROM Contact
        WHERE Id = :contactId
      ];
      out.anonymised = c.PMS_Anonymised__c == true;
      if (!out.anonymised) {
        out.contact.put('firstName', c.FirstName);
        out.contact.put('lastName', c.LastName);
        out.contact.put('email', c.Email);
        out.contact.put('phone', c.Phone);
        out.contact.put('mobile', c.MobilePhone);
        out.contact.put('street', c.MailingStreet);
        out.contact.put('postalCode', c.MailingPostalCode);
        out.contact.put('city', c.MailingCity);
        out.contact.put('country', c.MailingCountry);
      }
      Integer probe = ROW_LIMIT + 1;
      List<PMS_Booking__c> bs = [
        SELECT
          Id,
          Name,
          Status__c,
          Start__c,
          End__c,
          Total_Amount__c,
          Site__r.Name
        FROM PMS_Booking__c
        WHERE Primary_Contact__c = :contactId
        ORDER BY Start__c DESC
        LIMIT :probe
      ];
      if (bs.size() > ROW_LIMIT) {
        bs.remove(bs.size() - 1);
        out.truncated = true;
      }
      Set<Id> ids = new Set<Id>();
      for (PMS_Booking__c b : bs) {
        ids.add(b.Id);
        out.bookings.add(
          new Map<String, Object>{
            'number' => b.Name,
            'property' => b.Site__r?.Name,
            'status' => b.Status__c,
            'arrival' => b.Start__c,
            'departure' => b.End__c,
            'total' => b.Total_Amount__c
          }
        );
      }
      for (PMS_Invoice__c i : [
        SELECT
          Name,
          Issue_Date__c,
          Due_Date__c,
          Status__c,
          Total__c,
          Amount_Paid__c,
          Booking__r.Name
        FROM PMS_Invoice__c
        WHERE Booking__c IN :ids
        ORDER BY Issue_Date__c DESC
        LIMIT :ROW_LIMIT
      ]) {
        out.invoices.add(
          new Map<String, Object>{
            'number' => i.Name,
            'booking' => i.Booking__r?.Name,
            'issued' => i.Issue_Date__c,
            'due' => i.Due_Date__c,
            'status' => i.Status__c,
            'total' => i.Total__c,
            'paid' => i.Amount_Paid__c
          }
        );
      }
      out.openRequest = openRequest(contactId);
      return out;
    } catch (Exception e) {
      throw handled(e);
    }
  }

  @AuraEnabled
  public static RequestInfo requestErasure(String reason) {
    try {
      Id contactId = myContactId();
      // Serialise concurrent clicks: the contact row is the lock for "one open request".
      List<Contact> locked = [
        SELECT Id, PMS_Anonymised__c
        FROM Contact
        WHERE Id = :contactId
        FOR UPDATE
      ];
      if (locked.isEmpty() || locked[0].PMS_Anonymised__c == true) {
        throw new PMS_Exception('Your data has already been anonymised.');
      }
      if (openRequest(contactId) != null) {
        throw new PMS_Exception(
          'You already have an open request. We will answer it within 30 days.'
        );
      }
      PMS_Erasure_Request__c r = new PMS_Erasure_Request__c(
        Contact__c = contactId,
        Status__c = 'Requested',
        Requested_At__c = Datetime.now(),
        Reason__c = String.isBlank(reason) ? null : reason.trim().left(2000)
      );
      insert r;
      return openRequest(contactId);
    } catch (Exception e) {
      throw handled(e);
    }
  }

  private static RequestInfo openRequest(Id contactId) {
    List<PMS_Erasure_Request__c> rs = [
      SELECT Id, Status__c, Requested_At__c
      FROM PMS_Erasure_Request__c
      WHERE Contact__c = :contactId AND Status__c IN :OPEN
      ORDER BY CreatedDate DESC
      LIMIT 1
    ];
    if (rs.isEmpty()) {
      return null;
    }
    RequestInfo i = new RequestInfo();
    i.id = rs[0].Id;
    i.status = rs[0].Status__c;
    i.requestedAt = rs[0].Requested_At__c;
    return i;
  }

  private static Id myContactId() {
    if (testContactId != null) {
      return testContactId;
    }
    User u = [
      SELECT ContactId
      FROM User
      WHERE Id = :UserInfo.getUserId()
    ];
    if (u.ContactId == null) {
      throw new PMS_Exception(
        'This page is only available to customer accounts.'
      );
    }
    return u.ContactId;
  }

  private static AuraHandledException handled(Exception e) {
    String msg = e instanceof PMS_Exception
      ? e.getMessage()
      : 'Something went wrong. Please try again or contact us.';
    if (!(e instanceof PMS_Exception)) {
      System.debug(
        LoggingLevel.ERROR,
        'PMS portal privacy: ' + e.getMessage() + '\n' + e.getStackTraceString()
      );
    }
    AuraHandledException ex = new AuraHandledException(msg);
    ex.setMessage(msg);
    return ex;
  }
}
