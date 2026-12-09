/**
 * Payment retry on the booking site: one-time token (only its hash is stored), hold and room checks before the
 * Stripe callout, callout before DML, and the server-side outcome mapping.
 */
@isTest
private class PMS_PaymentRetryServiceTest {
  private static final String TZ = 'Europe/Stockholm';

  /** Same Idempotency-Key returns the same session, as Stripe does. GET answers the configured session body. */
  private class StripeMock implements HttpCalloutMock {
    public Integer posts = 0;
    public Integer gets = 0;
    public HttpRequest lastPost;
    public String getBody = '{"status":"open"}';
    private Map<String, String> sessionByKey = new Map<String, String>();

    public HttpResponse respond(HttpRequest req) {
      HttpResponse res = new HttpResponse();
      res.setStatusCode(200);
      if (req.getMethod() == 'GET') {
        gets++;
        res.setBody(getBody);
        return res;
      }
      posts++;
      lastPost = req;
      String key = req.getHeader('Idempotency-Key');
      if (!sessionByKey.containsKey(key)) {
        sessionByKey.put(key, 'cs_test_' + (sessionByKey.size() + 1));
      }
      String sid = sessionByKey.get(key);
      res.setBody(
        '{"id":"' +
          sid +
          '","url":"https://checkout.stripe.com/c/pay/' +
          sid +
          '","expires_at":' +
          (Datetime.now().addMinutes(35).getTime() / 1000) +
          '}'
      );
      return res;
    }
  }

  @TestSetup
  static void setup() {
    PMS_ExperienceTestFactory.grantPmsAccess(
      new List<String>{ 'PMS_Core_Admin', 'PMS_Stripe_Access' }
    );
    insert new PMS_Settings__c(
      SetupOwnerId = UserInfo.getOrganizationId(),
      Checkout_Return_URL__c = 'https://example.com/pay'
    );
  }

  private static String guestJson(String lastName) {
    return JSON.serialize(
      new Map<String, Object>{
        'firstName' => 'Web',
        'lastName' => lastName,
        'email' => lastName.toLowerCase() + '@example.com',
        'phone' => '+46 70 000 00 00',
        'notes' => '',
        'website' => '',
        'elapsedMs' => 8000
      }
    );
  }

  private static PMS_PublicBookingController.BookingResult hold(
    PMS_ExperienceTestFactory.Hotel h
  ) {
    Date arrive = PMS_ExperienceTestFactory.futureMonday();
    return PMS_PublicBookingController.bookStay(
      h.site.Id,
      h.doubleRoom.Id,
      String.valueOf(arrive),
      String.valueOf(arrive.addDays(2)),
      1,
      0,
      guestJson('Retry')
    );
  }

  /** A failed payment for the held booking, as the webhook leaves it. */
  private static PMS_Payment__c failedPayment(Id bookingId) {
    PMS_Booking__c b = [
      SELECT Account__c
      FROM PMS_Booking__c
      WHERE Id = :bookingId
    ];
    PMS_Invoice__c inv = [
      SELECT Id
      FROM PMS_Invoice__c
      WHERE Booking__c = :bookingId
      LIMIT 1
    ];
    PMS_Payment__c p = new PMS_Payment__c(
      Gateway_Reference__c = 'pi_failed_1',
      Amount__c = 100,
      Account__c = b.Account__c,
      Invoice__c = inv.Id,
      Booking__c = bookingId,
      Payment_Type__c = 'Payment',
      Method__c = 'Card',
      Received_Date__c = Date.today(),
      Status__c = 'Failed'
    );
    insert p;
    return p;
  }

  private static PMS_Payment__c reload(Id paymentId) {
    return [
      SELECT Id, Retry_Token_Hash__c, Retry_Expires_At__c, Retry_Used_At__c
      FROM PMS_Payment__c
      WHERE Id = :paymentId
    ];
  }

  private static void assertInvalid(String token, StripeMock m) {
    Integer postsBefore = m.posts;
    try {
      PMS_PaymentRetryService.retry(token);
      Assert.fail('Expected the generic invalid-link error');
    } catch (PMS_Exception e) {
      Assert.areEqual(PMS_PaymentRetryService.INVALID_LINK, e.getMessage());
    }
    Assert.areEqual(postsBefore, m.posts, 'no Stripe session for a bad link');
  }

  // ---------------------------------------------------------------- issueRetry

  @isTest
  static void issueStoresOnlyTheHashAndEmailsTheLink() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId);
      PMS_GuestNotifications.outbox.clear();

      Test.startTest();
      String token = PMS_PaymentRetryService.issueRetry(p.Id);
      Test.stopTest();

      Assert.isNotNull(token);
      Assert.areEqual(43, token.length(), '256-bit token, base64url');
      Assert.isFalse(
        token.contains('+') || token.contains('/') || token.contains('=')
      );
      PMS_Payment__c after = reload(p.Id);
      Assert.areEqual(64, after.Retry_Token_Hash__c.length());
      Assert.areNotEqual(token, after.Retry_Token_Hash__c);
      Assert.areEqual(
        PMS_PaymentRetryService.hash(token),
        after.Retry_Token_Hash__c
      );
      Assert.isNull(after.Retry_Used_At__c);
      Datetime created = [
        SELECT CreatedDate
        FROM PMS_Booking__c
        WHERE Id = :r.bookingId
      ]
      .CreatedDate;
      Assert.areEqual(
        created.addMinutes(PMS_WebBookingHold.HOLD_MINUTES),
        after.Retry_Expires_At__c,
        'link expires with the hold'
      );
      Assert.areEqual(1, PMS_GuestNotifications.outbox.size());
      Assert.isTrue(
        PMS_GuestNotifications.outbox[0]
          .getPlainTextBody()
          .contains('/?retry=' + token)
      );
    }
  }

  @isTest
  static void noRetryOnceTheHoldHasEnded() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId);
      Test.setCreatedDate(
        r.bookingId,
        Datetime.now().addMinutes(-PMS_WebBookingHold.HOLD_MINUTES - 5)
      );
      Assert.isNull(PMS_PaymentRetryService.issueRetry(p.Id));
      Assert.isNull(reload(p.Id).Retry_Token_Hash__c);
    }
  }

  // ---------------------------------------------------------------- retry

  @isTest
  static void retryCreatesSessionThenWritesAndTokenWorksOnce() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId);
      String token = PMS_PaymentRetryService.issueRetry(p.Id);
      StripeMock m = new StripeMock();
      Test.setMock(HttpCalloutMock.class, m);

      Test.startTest();
      String url = PMS_PublicBookingController.retryPayment(token);
      Test.stopTest();

      Assert.isTrue(url.startsWith('https://checkout.stripe.com/'), url);
      Assert.areEqual('retry:' + p.Id, m.lastPost.getHeader('Idempotency-Key'));
      String sent = EncodingUtil.urlDecode(m.lastPost.getBody(), 'UTF-8');
      Assert.isTrue(
        sent.contains('payment_intent_data[receipt_email]=retry@example.com'),
        sent
      );
      Assert.isTrue(sent.contains('pay=success&s={CHECKOUT_SESSION_ID}'), sent);
      Assert.isTrue(sent.contains('pay=expired&s={CHECKOUT_SESSION_ID}'), sent);
      Assert.isNotNull(reload(p.Id).Retry_Used_At__c);
      List<PMS_Payment__c> fresh = [
        SELECT Status__c, Booking__c, Amount__c
        FROM PMS_Payment__c
        WHERE Gateway_Reference__c = 'cs_test_1'
      ];
      Assert.areEqual(1, fresh.size());
      Assert.areEqual('Pending', fresh[0].Status__c);
      Assert.areEqual(r.bookingId, fresh[0].Booking__c);

      // Reuse is refused and creates no second session.
      assertInvalid(token, m);
    }
  }

  @isTest
  static void sameKeyGivesTheSameSessionAndNoDuplicatePayment() {
    // What a lost response looks like: the call is repeated with the same options, Stripe returns the same session.
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId);
      Id invId = [
        SELECT Id
        FROM PMS_Invoice__c
        WHERE Booking__c = :r.bookingId
        LIMIT 1
      ]
      .Id;
      StripeMock m = new StripeMock();
      Test.setMock(HttpCalloutMock.class, m);
      PMS_StripeCheckout.Options o = new PMS_StripeCheckout.Options();
      o.idempotencyKey = 'retry:' + p.Id;
      o.bookingSite = true;
      Test.startTest();
      PMS_StripeCheckout.Result a = PMS_StripeCheckout.createForVerifiedInvoice(
        invId,
        35,
        o
      );
      PMS_StripeCheckout.Result b = PMS_StripeCheckout.createForVerifiedInvoice(
        invId,
        35,
        o
      );
      Test.stopTest();
      Assert.areEqual(a.sessionId, b.sessionId);
      Assert.areEqual(a.url, b.url);
    }
  }

  @isTest
  static void unknownAndMalformedTokensAreRefused() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      StripeMock m = new StripeMock();
      Test.setMock(HttpCalloutMock.class, m);
      assertInvalid(PMS_PaymentRetryService.newToken(), m);
      assertInvalid('short', m);
      assertInvalid(null, m);
      assertInvalid('x'.repeat(43) + '!', m);
    }
  }

  @isTest
  static void expiredTokenIsRefused() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId);
      String token = PMS_PaymentRetryService.issueRetry(p.Id);
      update new PMS_Payment__c(
        Id = p.Id,
        Retry_Expires_At__c = Datetime.now().addMinutes(-1)
      );
      StripeMock m = new StripeMock();
      Test.setMock(HttpCalloutMock.class, m);
      Test.startTest();
      assertInvalid(token, m);
      Test.stopTest();
    }
  }

  @isTest
  static void aRoomTakenInTheMeantimeStopsBeforeStripe() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      Date arrive = PMS_ExperienceTestFactory.futureMonday();
      // Staged as in PMS_SlotTakenTest: save a rival on the room the hold will get, delete it, take the room with
      // the hold, then undelete the rival (undelete skips the overlap check). That is the state a lost race leaves.
      List<Id> ids = new List<Id>();
      for (PMS_Space__c room : h.rooms) {
        ids.add(room.Id);
      }
      ids.sort();
      PMS_Booking__c rival = new PMS_Booking__c(
        RecordTypeId = PMS_ModuleConfig.bookingRecordTypeId('Hotel'),
        Site__c = h.site.Id,
        Space__c = ids[0],
        Start__c = PMS_DateUtil.toDatetime(
          arrive,
          Time.newInstance(15, 0, 0, 0),
          TZ
        ),
        End__c = PMS_DateUtil.toDatetime(
          arrive.addDays(1),
          Time.newInstance(11, 0, 0, 0),
          TZ
        ),
        Status__c = 'Confirmed'
      );
      insert rival;
      delete rival;
      PMS_PublicBookingController.BookingResult r = hold(h);
      undelete rival;
      PMS_Payment__c p = failedPayment(r.bookingId);
      String token = PMS_PaymentRetryService.issueRetry(p.Id);
      StripeMock m = new StripeMock();
      Test.setMock(HttpCalloutMock.class, m);
      Test.startTest();
      try {
        PMS_PaymentRetryService.retry(token);
        Assert.fail('Expected the slot-taken error');
      } catch (PMS_SlotTakenException e) {
        Assert.areEqual(PMS_PaymentRetryService.SLOT_TAKEN, e.getMessage());
      }
      Test.stopTest();
      Assert.areEqual(0, m.posts, 'no session, so no charge');
      Assert.isNull(reload(p.Id).Retry_Used_At__c, 'link not burned');
    }
  }

  // ---------------------------------------------------------------- outcome

  @isTest
  static void outcomeMapsTheRecordedPaymentStatus() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId);
      PMS_Payment__c ok = p.clone(false);
      ok.Gateway_Reference__c = 'cs_okay_1';
      ok.Status__c = 'Succeeded';
      PMS_Payment__c bad = p.clone(false);
      bad.Gateway_Reference__c = 'cs_bad_1';
      bad.Status__c = 'Failed';
      insert new List<PMS_Payment__c>{ ok, bad };
      Assert.areEqual('success', PMS_PaymentRetryService.outcome('cs_okay_1'));
      Assert.areEqual('declined', PMS_PaymentRetryService.outcome('cs_bad_1'));
      // Status mapping, including Expired (a picklist value added with the webhook change).
      Assert.areEqual(
        'expired',
        PMS_PaymentRetryService.toOutcome(
          new PMS_Payment__c(Status__c = 'Expired')
        )
      );
      Assert.areEqual(
        'pending',
        PMS_PaymentRetryService.toOutcome(
          new PMS_Payment__c(Status__c = 'Pending')
        )
      );
      Assert.areEqual('pending', PMS_PaymentRetryService.toOutcome(null));
      // Garbage ids never reach Stripe.
      Assert.areEqual('pending', PMS_PaymentRetryService.outcome('../x'));
      Assert.areEqual('pending', PMS_PaymentRetryService.outcome(null));
    }
  }

  @isTest
  static void outcomeFollowsTheSessionsPaymentIntentAndNeverTrustsStripePaidAlone() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId); // pi_failed_1, Failed
      StripeMock m = new StripeMock();
      Test.setMock(HttpCalloutMock.class, m);
      // only sessions that one of our payment rows names are ever looked up
      List<PMS_Payment__c> own = new List<PMS_Payment__c>();
      for (
        String cs : new List<String>{
          'cs_via_pi_1',
          'cs_via_pi_2',
          'cs_exp_1',
          'cs_open_1'
        }
      ) {
        PMS_Payment__c row = p.clone(false);
        row.Gateway_Reference__c = 'row_' + cs;
        row.Checkout_Session_Id__c = cs;
        row.Status__c = 'Pending';
        own.add(row);
      }
      insert own;
      Test.startTest();
      m.getBody = '{"status":"complete","payment_status":"paid","payment_intent":"pi_failed_1"}';
      Assert.areEqual(
        'declined',
        PMS_PaymentRetryService.outcome('cs_via_pi_1')
      );
      m.getBody = '{"status":"complete","payment_status":"paid","payment_intent":"pi_not_recorded"}';
      Assert.areEqual(
        'pending',
        PMS_PaymentRetryService.outcome('cs_via_pi_2'),
        'paid but not recorded yet'
      );
      m.getBody = '{"status":"expired"}';
      Assert.areEqual('expired', PMS_PaymentRetryService.outcome('cs_exp_1'));
      m.getBody = '{"status":"open"}';
      Assert.areEqual('pending', PMS_PaymentRetryService.outcome('cs_open_1'));
      Test.stopTest();
    }
  }

  @isTest
  static void outcomeOfASessionThatIsNotOursNeverCallsStripe() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      StripeMock m = new StripeMock();
      Test.setMock(HttpCalloutMock.class, m);
      Test.startTest();
      Assert.areEqual(
        'pending',
        PMS_PaymentRetryService.outcome('cs_somebody_elses')
      );
      Test.stopTest();
      Assert.areEqual(
        0,
        m.gets,
        'no Stripe lookup for a session no payment row names'
      );
    }
  }

  @isTest
  static void outcomeFindsASessionByTheIdKeptAfterTheRowWasKeyedOnThePaymentIntent() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId);
      update new PMS_Payment__c(
        Id = p.Id,
        Status__c = 'Succeeded',
        Checkout_Session_Id__c = 'cs_kept_1'
      );
      Assert.areEqual('success', PMS_PaymentRetryService.outcome('cs_kept_1'));
    }
  }

  @isTest
  static void retryIsRefusedWhenLessThanThirtyMinutesOfTheHoldRemain() {
    System.runAs(new User(Id = UserInfo.getUserId())) {
      PMS_ExperienceTestFactory.Hotel h = PMS_ExperienceTestFactory.hotel(2);
      PMS_PublicBookingController.BookingResult r = hold(h);
      PMS_Payment__c p = failedPayment(r.bookingId);
      String token = PMS_PaymentRetryService.issueRetry(p.Id);
      Test.setCreatedDate(
        r.bookingId,
        Datetime.now().addMinutes(-PMS_WebBookingHold.HOLD_MINUTES + 25) // 25 minutes left
      );
      StripeMock m = new StripeMock();
      Test.setMock(HttpCalloutMock.class, m);
      try {
        PMS_PaymentRetryService.retry(token);
        Assert.fail(
          'a session cannot live 30 minutes inside a hold that ends sooner'
        );
      } catch (PMS_Exception e) {
        Assert.areEqual(PMS_PaymentRetryService.HOLD_TOO_SHORT, e.getMessage());
      }
      Assert.areEqual(0, m.posts);
      Assert.isNull(reload(p.Id).Retry_Used_At__c, 'the link stays unused');
    }
  }
}
