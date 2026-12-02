/** Flow / quick-action entry point for approving or rejecting a guest erasure request. Runs as the calling user. */
public with sharing class PMS_ErasureRequestInvocable {
  public class Request {
    @InvocableVariable(label='Erasure request Id' required=true)
    public Id requestId;
    @InvocableVariable(label='Approve (false = reject)' required=true)
    public Boolean approve;
    @InvocableVariable(label='Note')
    public String note;
  }

  public class Response {
    @InvocableVariable(label='Success')
    public Boolean success;
    @InvocableVariable(label='Message')
    public String message;
  }

  @InvocableMethod(
    label='PMS Decide Erasure Request'
    description='Approves (anonymises the guest) or rejects a guest erasure request and records the result.'
  )
  public static List<Response> decide(List<Request> requests) {
    List<Response> out = new List<Response>();
    for (Request q : requests) {
      Response r = new Response();
      try {
        PMS_ErasureRequestService.Decision d = PMS_ErasureRequestService.decide(
          q.requestId,
          q.approve,
          q.note
        );
        r.success = d.success;
        r.message = d.message;
      } catch (Exception e) {
        r.success = false;
        r.message = e.getMessage();
      }
      out.add(r);
    }
    return out;
  }
}
