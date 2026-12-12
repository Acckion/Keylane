import Foundation
import CryptoKit
package struct BootstrapFrames {
 enum Failure: Error { case invalid, tooLarge, incomplete }
 static let limit=8*1024*1024, chunkSize=300
 static func digest(_ bytes:Data)->String { SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined() }
 package struct Sender {
  private let bytes:Data, hash:String; private var offset=0,index=0,stage=0
  package init(_ bytes:Data)throws{guard !bytes.isEmpty,bytes.count<=BootstrapFrames.limit else{throw Failure.tooLarge};self.bytes=bytes;hash=BootstrapFrames.digest(bytes)}
  package mutating func next()->Data? {
   if stage==0{stage=1;return Data("B \(bytes.count) \(hash)\n".utf8)}
   if offset<bytes.count{let end=min(offset+BootstrapFrames.chunkSize,bytes.count),part=bytes.subdata(in:offset..<end);offset=end;index += 1;return Data("D \(index) \(part.base64EncodedString())\n".utf8)}
   if stage==1{stage=2;return Data("E\n".utf8)};return nil
  }
 }
 package struct Receiver {
  private var total:Int?,expectedHash:String?,index=0,finished=false;private var bytes=Data()
  package init() {}
  package mutating func accept(_ line:Data)throws->Data? {
   do { return try acceptChecked(line) } catch { finished=true; bytes=Data(); throw error }
  }
  private mutating func acceptChecked(_ line:Data)throws->Data? {
   guard !finished,line.count>1,line.count<=512,line.last==10,!line.dropLast().contains(10),let text=String(data:line.dropLast(),encoding:.utf8) else{throw Failure.invalid}
   let fields=text.split(separator:" ",omittingEmptySubsequences:false)
   if total==nil {
    guard fields.count==3,fields[0]=="B",let n=Int(fields[1]),String(n)==fields[1],n>0,n<=BootstrapFrames.limit,fields[2].count==64,fields[2].utf8.allSatisfy({(48...57).contains($0)||(97...102).contains($0)}) else{throw Failure.invalid}
    total=n;expectedHash=String(fields[2]);return nil
   }
   if fields == ["E"] {guard bytes.count==total,BootstrapFrames.digest(bytes)==expectedHash else{throw Failure.incomplete};finished=true;let result=bytes;bytes=Data();return result}
   guard fields.count==3,fields[0]=="D",let next=Int(fields[1]),next==index+1,String(next)==fields[1],let part=Data(base64Encoded:String(fields[2])),!part.isEmpty,part.count<=BootstrapFrames.chunkSize,part.base64EncodedString()==fields[2],let total,part.count==min(BootstrapFrames.chunkSize,total-bytes.count) else{throw Failure.invalid}
   index=next;bytes.append(part);return nil
  }
 }
}
