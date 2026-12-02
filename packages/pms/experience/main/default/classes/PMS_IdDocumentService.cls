/**
 * Guest ID image and drawn signature for online check-in. Called by PMS_CheckInService inside the check-in
 * transaction, so a rejected file rolls back the whole check-in (nothing half saved, safe to retry).
 *
 * ID image: jpg, jpeg, png or pdf only. The type is decided by the file's first bytes, not by the file name, and the
 * name must agree with it. Size is capped (MAX_ID_BYTES) so the base64 string and the decoded blob both fit the Apex
 * heap. The file is linked to the Check-In record only: ShareType V, Visibility InternalUsers, and no
 * ContentDistribution (public link) is ever created, so only staff with access to the check-in can open it.
 * The ContentDocument Id and the deletion date (check-out + ID retention days) are stored on the check-in;
 * PMS_IdRetentionBatch (Core) deletes the file when due.
 */
public inherited sharing class PMS_IdDocumentService {
  /** Decoded size cap. Base64 of this is about 2 MB; Apex heap is 6 MB and the page sends one string. */
  public static final Integer MAX_ID_BYTES = 1500000;
  public static final Integer MAX_SIGNATURE_BYTES = 300000;
  public static final Set<String> ID_EXTENSIONS = new Set<String>{
    'jpg',
    'jpeg',
    'png',
    'pdf'
  };

  /** Validates and stores the ID image for the check-in; returns the ContentDocument Id. */
  public static Id attachId(
    PMS_Check_In__c checkIn,
    PMS_Booking__c booking,
    String fileName,
    String base64
  ) {
    String ext = extensionOf(fileName);
    if (ext == null || !ID_EXTENSIONS.contains(ext)) {
      throw new PMS_Exception(
        'Please upload your ID as a JPG, PNG or PDF file.'
      );
    }
    String raw = strip(base64);
    String detected = detectType(raw);
    if (detected == null || detected != normalise(ext)) {
      throw new PMS_Exception(
        'That file does not look like a ' +
          ext.toUpperCase() +
          '. Please upload a JPG, PNG or PDF.'
      );
    }
    Id docId = store(
      checkIn.Id,
      'ID document ' + checkIn.Name,
      'id-' + checkIn.Id + '.' + ext,
      decode(raw, MAX_ID_BYTES)
    );
    Integer days = PMS_IdRetentionBatch.retentionDays();
    Date due = booking?.End__c == null
      ? Date.today().addDays(days)
      : PMS_IdRetentionBatch.dueDate(
          booking.End__c,
          booking.Site__r?.Time_Zone__c,
          days
        );
    update new PMS_Check_In__c(
      Id = checkIn.Id,
      ID_File_Id__c = docId,
      ID_Retention_Due__c = due
    );
    return docId;
  }

  /** Stores the drawn signature (PNG data URL or bare base64); returns the ContentDocument Id. */
  public static Id attachSignature(PMS_Check_In__c checkIn, String pngBase64) {
    String raw = strip(pngBase64);
    if (detectType(raw) != 'png') {
      throw new PMS_Exception(
        'The drawn signature could not be read. Please draw it again or type your name.'
      );
    }
    Id docId = store(
      checkIn.Id,
      'Signature ' + checkIn.Name,
      'signature-' + checkIn.Id + '.png',
      decode(raw, MAX_SIGNATURE_BYTES)
    );
    update new PMS_Check_In__c(Id = checkIn.Id, Signature_File_Id__c = docId);
    return docId;
  }

  // ------------------------------------------------------------------ helpers

  private static Id store(Id checkInId, String title, String path, Blob data) {
    ContentVersion v = new ContentVersion(
      Title = title.left(255),
      PathOnClient = path,
      VersionData = data
    );
    insert v;
    Id docId = [
      SELECT ContentDocumentId
      FROM ContentVersion
      WHERE Id = :v.Id
    ]
    .ContentDocumentId;
    insert new ContentDocumentLink(
      ContentDocumentId = docId,
      LinkedEntityId = checkInId,
      ShareType = 'V',
      Visibility = 'InternalUsers'
    );
    return docId;
  }

  /** Drops a data-URL prefix ("data:image/png;base64,") and whitespace. */
  private static String strip(String base64) {
    if (String.isBlank(base64)) {
      throw new PMS_Exception('The file is empty.');
    }
    String raw = base64.contains(',') ? base64.substringAfter(',') : base64;
    return raw.deleteWhitespace();
  }

  private static Blob decode(String raw, Integer maxBytes) {
    // Check the string first: decoding a huge value would blow the heap before we could refuse it.
    if (raw.length() > (maxBytes / 3 + 1) * 4 + 8) {
      throw tooLarge(maxBytes);
    }
    Blob data;
    try {
      data = EncodingUtil.base64Decode(raw);
    } catch (Exception e) {
      throw new PMS_Exception('The file could not be read. Please try again.');
    }
    if (data.size() == 0) {
      throw new PMS_Exception('The file is empty.');
    }
    if (data.size() > maxBytes) {
      throw tooLarge(maxBytes);
    }
    return data;
  }

  private static PMS_Exception tooLarge(Integer maxBytes) {
    return new PMS_Exception(
      'That file is too large. The limit is ' +
        (Decimal.valueOf(maxBytes) / 1000000).setScale(1) +
        ' MB.'
    );
  }

  private static String extensionOf(String fileName) {
    if (String.isBlank(fileName) || !fileName.contains('.')) {
      return null;
    }
    return fileName.substringAfterLast('.').trim().toLowerCase();
  }

  private static String normalise(String ext) {
    return ext == 'jpeg' ? 'jpg' : ext;
  }

  /** jpg, png or pdf by the first bytes (read from the first 16 base64 characters); null otherwise. */
  @TestVisible
  private static String detectType(String raw) {
    if (raw == null || raw.length() < 12) {
      return null;
    }
    String hex;
    try {
      hex = EncodingUtil.convertToHex(EncodingUtil.base64Decode(raw.left(12)));
    } catch (Exception e) {
      return null;
    }
    if (hex.startsWith('ffd8ff')) {
      return 'jpg';
    }
    if (hex.startsWith('89504e470d0a1a0a')) {
      return 'png';
    }
    if (hex.startsWith('25504446')) {
      return 'pdf';
    }
    return null;
  }
}
