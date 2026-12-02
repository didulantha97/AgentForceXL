/**
 * Staff decision on a guest's erasure request (PMS_Erasure_Request__c, created from the portal).
 * Approving runs PMS_GuestErasureService.anonymise, which itself requires the PMS_Guest_Privacy permission and
 * refuses guests with open stays or unpaid balances. The outcome is written to Result:
 *   anonymised        -> Status Done
 *   blocked or failed -> Status stays Approved with the reason, so staff can retry once the blocker is gone
 *   rejected          -> Status Rejected with the note
 * Records are never deleted here; bookkeeping records are kept and anonymised by the erasure service.
 */
public inherited sharing class PMS_ErasureRequestService {
  public class Decision {
    public Boolean success = false;
    public String message;
  }

  public static Decision decide(Id requestId, Boolean approve, String note) {
    Decision d = new Decision();
    List<PMS_Erasure_Request__c> rs = [
      SELECT Id, Name, Status__c, Contact__c
      FROM PMS_Erasure_Request__c
      WHERE Id = :requestId
      FOR UPDATE
    ];
    if (rs.isEmpty()) {
      d.message = 'Request not found.';
      return d;
    }
    PMS_Erasure_Request__c r = rs[0];
    if (r.Status__c != 'Requested' && r.Status__c != 'Approved') {
      d.message = 'This request is already ' + r.Status__c + '.';
      return d;
    }
    r.Decided_By__c = UserInfo.getUserId();
    r.Decided_At__c = Datetime.now();
    if (approve != true) {
      r.Status__c = 'Rejected';
      r.Result__c = String.isBlank(note) ? 'Rejected.' : note.left(4000);
      update r;
      d.success = true;
      d.message = 'Request rejected.';
      return d;
    }
    r.Status__c = 'Approved';
    if (r.Contact__c == null) {
      r.Result__c = 'The contact no longer exists.';
      update r;
      d.message = r.Result__c;
      return d;
    }
    PMS_GuestErasureService.Result res = PMS_GuestErasureService.anonymise(
      r.Contact__c,
      'Portal erasure request ' + r.Name
    );
    if (res != null && res.success) {
      r.Status__c = 'Done';
      r.Result__c = ('Anonymised. ' + String.valueOf(res.counts)).left(4000);
      d.success = true;
    } else {
      r.Result__c = (res == null ? 'No result.' : res.message).left(4000);
    }
    d.message = r.Result__c;
    update r;
    return d;
  }
}
